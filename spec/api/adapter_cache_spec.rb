# frozen_string_literal: true

# Value parameters that validate alike share one Model::TypeAdapter, within one app.
module AdapterCacheSpec
  include Adornment::API::Parameters

  # Default factories (shareable, as a parameter's default must be): two lambdas are two factories.
  FACTORY = Ractor.make_shareable(-> { 1 })
  OTHER_FACTORY = Ractor.make_shareable(-> { 1 })

  RSpec.describe "parameter adapter cache" do
    let(:out) { Models.build(v: ANY) }

    def adapters(app) = app.operations.flat_map { |handler| handler.plan.params }.to_h { |param| [param.name, param.caster.adapter] }

    it "shares one adapter between equal declarations, not across types, constraints or defaults" do
      out = self.out
      app = build(endpoint do
        Get "/x"
        Output out
        Params a: Query[Integer], b: Query[Integer], ge1: Query[Integer, ge: 1], ge2: Query[Integer, ge: 2], text: Query[String],
               d1: Query[Integer, default: 1], d1b: Query[Integer, default: 1], d2: Query[Integer, default: 2],
               f1: Query[Integer, default: FACTORY], f1b: Query[Integer, default: FACTORY], f2: Query[Integer, default: OTHER_FACTORY]
        define_method(:x) { |a:, b:, ge1:, ge2:, text:, d1:, d1b:, d2:, f1:, f1b:, f2:| { v: 1 } }
      end)
      found = adapters(app)
      expect(found[:a]).to equal(found[:b])
      expect(found[:d1]).to equal(found[:d1b])
      expect(found[:f1]).to equal(found[:f1b]) # the same factory
      distinct = found.values_at(:a, :ge1, :ge2, :text, :d1, :d2, :f1, :f2)
      expect(distinct.uniq(&:__id__).size).to eq(distinct.size)
    end

    it "shares one adapter whatever the wire name, source or documentation" do
      out = self.out
      app = build(endpoint do
        Get "/x/{id}"
        Output out
        Params id: Path[Integer], page: Query[Integer, alias: "p"], size: Query[Integer, alias: "page-size", description: "rows"],
               trace: Header[Integer], seen: Cookie[Integer]
        define_method(:x) { |id:, page:, size:, trace:, seen:| { v: 1 } }
      end)
      expect(adapters(app).values.uniq(&:__id__).size).to eq(1)
    end

    it "keeps each parameter's own loc in a 422 while they share an adapter" do
      out = self.out
      app = build(endpoint do
        Get "/x"
        Output out
        Params page: Query[Integer, alias: "p"], size: Query[Integer, alias: "page-size"]
        define_method(:x) { |page:, size:| { v: 1 } }
      end)
      response = request(app, :get, "/x?p=a&page-size=b")
      expect(response.status).to eq(422)
      expect(body_of(response)["detail"].map { |d| [d["loc"], d["type"]] })
        .to contain_exactly([%w[query p], "int_parsing"], [%w[query page-size], "int_parsing"])
    end

    it "builds the adapters for each app: two apps never share one" do
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params page: Query[Integer]
        define_method(:x) { |page:| { v: 1 } }
      end
      first = adapters(build(klass))[:page]
      second = adapters(build(klass))[:page]
      expect(first).not_to equal(second)
    end

    it "reports an adapter that cannot be built once, naming every declaration that uses it" do
      allow(Adornment::Model::TypeAdapter).to receive(:new).and_wrap_original do |original, *args, **kwargs|
        field = args.first
        raise Adornment::Model::DefinitionError, "cannot compile" if field.respond_to?(:constraints) && field.constraints == { ge: 7 }

        original.call(*args, **kwargs)
      end
      out = self.out
      other = endpoint("OtherEndpoint") do
        Get "/y"
        Output out
        Params n: Header[Integer, ge: 7]
        define_method(:y) { |n:| { v: 1 } }
      end
      problems = registry_problems do
        build(endpoint do
          Get "/x"
          Output out
          Params a: Query[Integer, ge: 7], b: Query[Integer, ge: 7, alias: "bee"]
          define_method(:x) { |a:, b:| { v: 1 } }
        end, other)
      end
      expect(problems.grep(/cannot compile/)).to eq(["TestEndpoint#x a, TestEndpoint#x b, OtherEndpoint#y n: cannot compile"])
    end
  end
end
