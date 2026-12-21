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
    end

    it "maps dry-validation messages to issues (predicate or rule, path, raw input)" do
      contract = Class.new(Dry::Validation::Contract) do
        json { required(:n).hash { required(:b).filled(:integer) } }
        rule { base.failure("base broken") }
      end
      issues = R::Schema.build(contract).validate("n" => { "b" => "zz" }).issues
      expect(issues).to contain_exactly(
        R::Schema::Issue.new(type: "int?", path: %i[n b], message: "must be an integer", input: "zz"),
        R::Schema::Issue.new(type: "rule", path: [], message: "base broken", input: { "n" => { "b" => "zz" } })
      )
    end
  end
end
