# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module ConcurrencySpec
  include Adornment::API::Parameters

  RSpec.describe "concurrency" do
    it "serves concurrent requests with isolated endpoint instances and request-scoped dependencies" do
      out = Models.build(id: Integer, seen: Integer)
      stub_const("Token", Class.new do
        include R::Deps[]

        attr_reader :id

        Params id: Path[Integer]
        def initialize(id:) = (@id = id)
      end)
      klass = endpoint do
        Get "/echo/{id}"
        Output out
        Params id: Path[Integer], token: Dep[Token]
        define_method(:echo) do |id:, token:|
          @id = id
          sleep(rand / 1000)
          { id: @id, seen: token.id }
        end
      end
      app = build(klass, strict: true)

      results = Array.new(8) do |t|
        Thread.new do
          Array.new(50) do |i|
            id = (t * 1000) + i
            body = JSON.parse(app.call(Rack::MockRequest.env_for("/echo/#{id}"))[2].first)
            body == { "id" => id, "seen" => id }
          end
        end
      end.flat_map(&:value)
      expect(results).to all(be(true))
    end
  end
end
