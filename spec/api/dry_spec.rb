# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module DrySpec
  include Adornment::API::Parameters

  require "adornment/api/dry"

  RSpec.describe "optional dry-rb integration" do
    it "is not loaded by adornment/api itself" do
      lib = File.expand_path("../../lib", __dir__)
      core = File.join(Gem.loaded_specs.fetch("adornment-core").full_gem_path, "lib") # wherever Bundler found it
      loaded = IO.popen([RbConfig.ruby, "-I", lib, "-I", core, "-e",
                         'require "adornment/api"; print $LOADED_FEATURES.grep(%r{/dry/}).size'], &:read)
      expect(loaded).to eq("0")
    end

    describe "contracts" do
      before do
        stub_const("ItemContract", Class.new(Dry::Validation::Contract) do
          json do
            required(:name).filled(:string)
            required(:price).filled(:decimal, gt?: 0)
          end
          rule(:name) { key.failure("must not start with a digit") if value.match?(/\A\d/) }
        end)
      end

      it "is not a parameter type: parameters are adornment-model Fields" do
        stub_const("PageIn", Dry::Schema.Params { optional(:limit).value(:integer, lteq?: 100) })
        expect { endpoint { Params item: Body[ItemContract] } }
          .to raise_error(Adornment::Model::DefinitionError, /unsupported field type ItemContract/)
        expect { endpoint { Params paging: Query[PageIn] } }.to raise_error(Adornment::Model::DefinitionError, /is not a type/)
      end

      it "names an output component after the contract and notes rules in OpenAPI" do
        klass = endpoint do
          Get "/items/1"
          Output ItemContract
          define_method(:show) { { name: "Lamp", price: 12.5 } }
        end
        doc = build(klass, info: { title: "T", version: "1" }).openapi
        expect(doc.dig("components", "schemas", "ItemContract", "properties", "name", "description"))
          .to eq("Also validated by contract rules.")
      end
    end

    describe "JSON Schema from dry-schema" do
      def json_schema_of(processor) = R::Schema.build(processor).json_schema("test")

      it "drops $schema, stringifies keys and translates Ruby regex anchors" do
        schema = json_schema_of(Dry::Schema.JSON { required(:slug).filled(:string, format?: /\A[a-z]+\z/) })
        expect(schema).to eq("type" => "object", "required" => ["slug"],
                             "properties" => { "slug" => { "type" => "string", "minLength" => 1, "pattern" => "^[a-z]+$" } })
      end

      it "falls back to loose mode, with a warning, for predicates it cannot express" do
        processor = Dry::Schema.JSON { required(:a).filled(:string, excluded_from?: %w[x]) }
        expect { expect(json_schema_of(processor).dig("properties", "a")).to eq("type" => "string", "minLength" => 1) }
          .to output(/excluded_from\?.*loose mode/).to_stderr
      end

      it "documents a plain object, with a warning, when the extension crashes" do
        processor = Dry::Schema.JSON { required(:a).filled(:string, size?: 2..4) }
        expect { expect(json_schema_of(processor)).to eq("type" => "object") }.to output(/documented as a plain object/).to_stderr
      end

      it "documents a plain object when loose mode crashes too, with a warning for each" do
        processor = Dry::Schema.JSON do
          required(:a).filled(:string, excluded_from?: %w[x])
          required(:b).filled(:string, size?: 2..4)
        end
        expect { expect(json_schema_of(processor)).to eq("type" => "object") }
          .to output(/loose mode.*documented as a plain object/m).to_stderr
      end

      it "writes the Symbols of an enum as Strings" do
        processor = Dry::Schema.JSON { required(:size).value(included_in?: %i[small large]) }
        expect(json_schema_of(processor)["properties"]).to eq("size" => { "enum" => %w[small large] })
      end
    end

    describe "a Dry::Schema processor as an output" do
      it "keeps the declared keys and is named after its constant, or else its operation" do
        shop = stub_const("Shop", Module.new)
        shop.autoload(:Later, "/not/loaded/to/find/a/name")
        shop.autoload(:Gone, $LOADED_FEATURES.grep(/spec_helper/).first) # loaded, and defines no Shop::Gone
        stub_const("Shop::ItemSchema", item = Dry::Schema.JSON { required(:name).filled(:string) })
        app = build(endpoint("Shop::ItemsEndpoint") do
          Get "/named"
          Output item
          define_method(:named) { { name: "Lamp", cost: 3 } }

          Get "/unnamed"
          Output(Dry::Schema.JSON { required(:size).filled(:integer) })
          define_method(:unnamed) { { size: 1 } }
        end)
        expect(body_of(request(app, :get, "/named"))).to eq("name" => "Lamp")
        schemas = %w[/named /unnamed].map { |path| app.openapi.dig("paths", path, "get", "responses", "200", "content", "application/json", "schema", "$ref") }
        expect(schemas).to eq(["#/components/schemas/Shop.ItemSchema", "#/components/schemas/UnnamedUnnamedGet200"])
      end
    end

    it "maps dry-validation messages to issues (predicate or rule, path, raw input)" do
      contract = Class.new(Dry::Validation::Contract) do
        json { required(:n).hash { required(:b).filled(:integer) } }
        rule { base.failure("base broken") }
      end
      missing = R::Schema.build(contract).validate("n" => {}).issues.first
      expect(missing).to have_attributes(type: "key?", path: %i[n b], message: "is missing", input: {}) # the object it is missing from
      issues = R::Schema.build(contract).validate("n" => { "b" => "zz" }).issues
      expect(issues).to contain_exactly(
        R::Schema::Issue.new(type: "int?", path: %i[n b], message: "must be an integer", input: "zz"),
        R::Schema::Issue.new(type: "rule", path: [], message: "base broken", input: { "n" => { "b" => "zz" } })
      )
    end

    it "gives a rule's message the input at its path, or nil where there is none" do
      contract = Class.new(Dry::Validation::Contract) do
        json do
          required(:size).hash { required(:width).filled(:integer) }
          required(:tags).array(:string)
        end
        rule(size: :width) { key.failure("too wide") }
        rule(:tags) do
          key([:tags, 1]).failure("unknown")
          key(%i[tags first]).failure("unknown") # an Array has no member "first"
          key(%i[size width unit]).failure("unknown") # nor an Integer any member
        end
      end
      adapter = R::Schema.build(contract.new) # an instance: a contract that takes dependencies
      issues = adapter.validate(size: { width: 9 }, "tags" => %w[a b]).issues # an output's keys may be Symbols
      expect(issues.map { |issue| [issue.path, issue.input] }).to eq([[%i[size width], 9], [[:tags, 1], "b"], [%i[tags first], nil], [%i[size width unit], nil]])
      expect(adapter.json_schema["properties"].transform_values { |property| property["description"] })
        .to eq("size" => "Also validated by contract rules.", "tags" => "Also validated by contract rules.")
      expect([adapter.default_name, adapter.identity]).to eq([nil, contract])
    end
  end
end
