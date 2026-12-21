# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SchemaSpec
  include Adornment::API::Parameters

  RSpec.describe "schema adapters" do
    it "plugs in a new schema library without touching the core" do
      shape = Struct.new(:fields) # a toy schema library: required String fields
      adapter = Class.new do
        define_singleton_method(:handles?) { |schema| schema.is_a?(shape) }
        def initialize(schema) = @schema = schema
        def default_name = "Toy#{@schema.fields.join}"
        def identity = @schema

        def validate(input)
          issues = @schema.fields.reject { |f| input[f.to_s].is_a?(String) || input[f].is_a?(String) }.map do |f|
            R::Schema::Issue.new(type: "string?", path: [f], message: "must be a string", input: input[f.to_s])
          end
          R::Schema::Result.new(value: @schema.fields.to_h { |f| [f, input[f.to_s] || input[f]] }, issues: issues)
        end
        alias_method :dump, :validate

        def json_schema(_label = nil)
          { "type" => "object", "properties" => @schema.fields.to_h { |f| [f.to_s, { "type" => "string" }] },
            "required" => @schema.fields.map(&:to_s) }
        end
      end
      R::Schema.register(shape, adapter)

      person = shape.new(%i[name])
      stub_const("PersonIn", person)
      klass = endpoint do
        Get "/people/{name}"
        Output person
        Params name: Path[String]
        define_method(:show) { |name:| { name: name.upcase, extra: 1 } }
      end
      app = build(klass, info: { title: "T", version: "1" })
      expect(body_of(request(app, :get, "/people/ann"))).to eq("name" => "ANN")
      expect(app.openapi.dig("components", "schemas", "Toyname", "required")).to eq(["name"])
      # Parameters are adornment-model Fields: their types are the model's, never an adapter's.
      expect { endpoint { Params person: Body[PersonIn] } }.to raise_error(Adornment::Model::DefinitionError, /is not a type/)
    ensure
      R::Schema.instance_variable_set(:@adapters, R::Schema.adapters.except(shape).freeze)
    end
  end
end
