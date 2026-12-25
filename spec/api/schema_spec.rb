# frozen_string_literal: true

# The adapter protocol: what plugs in another schema library, and what adornment-model's own
# classes answer. Block-bodied endpoints below resolve constants lexically: this module makes the
# markers visible.
module SchemaSpec
  include Adornment::API::Parameters

  # A toy schema library: an object with these required String fields.
  Shape = Struct.new(:fields)

  class ShapeAdapter
    def self.handles?(schema) = schema.is_a?(Shape)

    def initialize(shape)
      @shape = shape
    end

    def default_name = "Shape#{@shape.fields.join}"
    def identity = @shape

    def validate(input)
      issues = @shape.fields.reject { |field| input[field].is_a?(String) }.map do |field|
        R::Schema::Issue.new(type: "string?", path: [field], message: "must be a string", input: input[field])
      end
      R::Schema::Result.new(value: input.slice(*@shape.fields), issues: issues)
    end
    alias dump validate

    def json_schema(_label = nil)
      { "type" => "object", "properties" => @shape.fields.to_h { |field| [field.to_s, { "type" => "string" }] },
        "required" => @shape.fields.map(&:to_s) }
    end
  end

  class Search
    include Adornment::Model[]

    Field String, min_length: 3
    attr_reader :term

    Field List[String], default: []
    attr_reader :tags
  end

  # An adapter for one Model class: the search term is read without the spaces around it.
  class SearchAdapter
    def self.handles?(schema) = schema == Search

    def initialize(model)
      @adapter = R::ModelAdapter.new(model)
    end

    def model_fields = @adapter.model_fields
    def json_schema(label = nil) = @adapter.json_schema(label)
    def default_name = "TrimmedSearch"
    def identity = Search
    def validate(input) = @adapter.validate(input.merge("term" => input["term"].to_s.strip))
    def dump(value) = @adapter.dump(value)
  end

  class Letter
    include Adornment::Model[]

    Field Any
    attr_reader :scan
  end

  # An adapter that takes a file where the model says Any.
  class LetterAdapter < R::ModelAdapter
    def self.handles?(schema) = schema == Letter

    def with_casing(_style) = self
    def for_input(_input) = self
    def validate(input) = super(input.merge("scan" => R::UploadFile.from(input["scan"])))
  end

  RSpec.describe "schema adapters" do
    around do |example|
      registered = R::Schema.adapters
      R::Schema.register(Shape, ShapeAdapter)
      example.run
    ensure
      R::Schema.instance_variable_set(:@adapters, registered)
    end

    describe "of another schema library" do
      let(:person) { Shape.new(%i[name]) }

      # GET /person answers `answer`, declared as this output.
      def app_answering(answer, output = person)
        build(endpoint do
          Get "/person"
          Output output
          define_method(:show) { answer }
        end)
      end

      # What the app logged about the 500 it answered.
      def failure_of(app)
        errors = StringIO.new
        expect(request(app, :get, "/person", env: { "rack.errors" => errors }).status).to eq(500)
        errors.string
      end

      it "describes and writes an output" do
        app = app_answering({ name: "Ann", age: 30 })
        expect(body_of(request(app, :get, "/person"))).to eq("name" => "Ann")
        expect(app.openapi.dig("components", "schemas", "Shapename", "required")).to eq(["name"])
      end

      it "is given a Hash: a Struct's or a Data object's too, and nothing else" do
        [Struct.new(:name).new("Ann"), Data.define(:name).new(name: "Ann")].each do |value|
          expect(body_of(request(app_answering(value), :get, "/person"))).to eq("name" => "Ann")
        end
        expect(failure_of(app_answering("Ann"))).to include("returned String, expected a Hash")
      end

      it "answers a value the adapter refuses as a server error" do
        expect(failure_of(app_answering({ name: 5 }))).to include("name must be a string")
      end

      it "is no parameter type: parameters are adornment-model Fields" do
        stub_const("PersonIn", person)
        expect { endpoint { Params person: Body[PersonIn] } }.to raise_error(Adornment::Model::DefinitionError, /is not a type/)
      end
    end

    it "decides itself what it takes, a file for an Any too" do
      R::Schema.register(Letter, LetterAdapter)
      out = Models.build(text: String)
      app = build(endpoint do
        Post "/letters"
        Output out
        Params letter: Form[Letter]
        define_method(:create) { |letter:| { text: letter.scan.read } }
      end)
      expect(body_of(request(app, :post, "/letters", env: multipart([["scan", ["a.txt", "hello"]]])))).to eq("text" => "hello")
    end

    describe "of one Model class" do
      before { R::Schema.register(Search, SearchAdapter) }

      let(:app) do
        build(endpoint do
          Get "/search"
          Output Search
          Raises R::NotFound
          Params search: Query[Search]
          define_method(:show) { |search:| search.term == "none" ? raise(R::NotFound.new.at(:search, :term)) : search.to_h }

          Post "/search"
          Output nil, status: 204
          Raises R::NotFound
          Params search: Body[Optional[Search], default: nil]
          define_method(:create) { |search:| raise R::NotFound.new.at(*(search.term == "none" ? [:search] : %i[search term])) }
        end, error_renderer: :json_api)
      end

      it "reads a query field by field, and a body" do
        expect(body_of(request(app, :get, "/search?term=+lamp+&tags=a&tags=b"))).to eq("term" => "lamp", "tags" => %w[a b])
        response = request(app, :get, "/search?term=+a+++")
        expect([response.status, body_of(response).dig("errors", 0, "source")]).to eq([422, { "parameter" => "term" }])
        expect(request(app, :post, "/search", json: { term: "a" }).status).to eq(422)
      end

      it "locates the fields of the query it names; of a body it knows the whole only" do
        expect(body_of(request(app, :get, "/search?term=none")).dig("errors", 0, "source")).to eq("parameter" => "term")
        source_of = -> (term) { body_of(request(app, :post, "/search", json: { term: term }))["errors"][0]["source"] }
        expect([source_of.call("none"), source_of.call("lamp")]).to eq([{ "pointer" => "" }, nil])
      end

      it "describes both" do
        get, post = app.openapi["paths"]["/search"].values_at("get", "post")
        expect(get["parameters"].map { |parameter| parameter.values_at("name", "required") }).to eq([["term", true], ["tags", false]])
        expect(post.dig("requestBody", "content", "application/json", "schema", "anyOf", 0, "$ref") ||
               post.dig("requestBody", "content", "application/json", "schema", "$ref")).to end_with("/TrimmedSearch")
      end

      it "takes no casing: the names are the adapter's" do
        problems = registry_problems do
          build(endpoint do
            Get "/search"
            Output nil, status: 204
            Params search: Query[Search, casing: :camel]
            define_method(:show) { |search:| nil }

            Post "/search"
            Output nil, status: 204
            Params search: Body[Search, casing: :camel]
            define_method(:create) { |search:| nil }
          end)
        end
        expect(problems).to eq(["TestEndpoint#show: search: casing: applies to Model classes, not to SchemaSpec::Search",
                                "TestEndpoint#create: search: casing: applies to Model classes, not to SchemaSpec::Search"])
      end
    end

    describe "of adornment-model classes" do
      let(:adapter) { R::Schema.build(Search) }

      it "answers the protocol" do
        expect(adapter.validate({ "term" => "lamp" }).value).to eq(Search.new(term: "lamp"))
        expect(adapter.validate({ "term" => "a" }).issues.map(&:path)).to eq([[:term]])
        expect(adapter.dump({ term: "lamp" }).value).to eq(term: "lamp", tags: [])
        expect(adapter.dump({ term: "a" })).to have_attributes(value: nil, success?: false)
        expect(adapter.json_schema["title"]).to eq("Search")
        expect(adapter.json_schema("Shop.SearchIn")["title"]).to eq("SearchIn")
        expect([adapter.default_name, adapter.identity]).to eq(["SchemaSpec.Search", Search])
        expect(R::ModelAdapter.new(Models.build(term: String)).default_name).to be_nil
      end

      it "is another adapter in a casing, or for output" do
        cased = adapter.with_casing(:camel)
        expect([adapter.with_casing(nil), cased.identity]).to eq([adapter, [Search, :camel]])
        expect(cased.json_schema["properties"].keys).to eq(%w[term tags])
        output = adapter.for_output
        expect([output.direction, output.for_output]).to eq([:output, output])
      end
    end
  end
end
