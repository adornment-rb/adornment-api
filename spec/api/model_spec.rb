# frozen_string_literal: true

require "json_schemer"

# adornment-model classes as adornment-api models: requests build instances, responses dump
# them, OpenAPI places their schemas in components.
module ModelSpec
  class Dimensions
    include Adornment::Model[extra: :forbid]

    Field Integer, gt: 0
    attr_reader :w

    Field Integer, gt: 0
    attr_reader :h
  end

  class CreateItem
    include Adornment::Model[extra: :forbid]

    Field String, min_length: 1
    attr_reader :name

    Field Float, gt: 0
    attr_reader :price

    Field List[String], default: []
    attr_reader :tags

    Field Optional[Dimensions], default: nil
    attr_reader :size
  end

  class ItemResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field Float
    attr_reader :price

    # Counts validations: a returned instance must be dumped, not validated again.
    Validates(:name)
    def self.count(name)
      self.validations += 1
      name
    end

    class << self
      attr_accessor :validations
    end
  end

  class Filters
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil
    attr_reader :q

    Field Integer, default: 10, le: 50
    attr_reader :limit

    Field List[Integer], default: []
    attr_reader :ids
  end

  # Used as input and as output: its two schemas differ (a default is required in output).
  class Note
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :text

    Field Boolean, default: false
    attr_reader :pinned
  end

  class Tree
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :name
  end

  class Tree
    Field List[Tree], default: []
    attr_reader :children
  end

  class TreesEndpoint
    include Adornment::API::Endpoint

    Post "/trees"
    Output [Tree]
    Params tree: Body[Tree], more: Body[List[Tree], default: []]
    def create(tree:, more:) = [tree, *more]
  end

  Record = Struct.new(:id, :name, :price, :secret)
  Size = Data.define(:w, :h)

  class ItemsEndpoint
    include Adornment::API::Endpoint

    Post "/items"
    Output ItemResponse, status: 201
    Params item: Body[CreateItem]
    def create(item:)
      raise "not a model instance" unless item.is_a?(CreateItem) && item.frozen?

      Record.new(id: 1, name: item.name, price: item.price, secret: "s")
    end

    Get "/items/{id}"
    Output ItemResponse
    Params id: Path[Integer]
    # an instance: dumped, not validated again
    def show(id:) = ItemResponse.new(id: id, name: "Lamp", price: 2.5)

    Get "/broken"
    Output ItemResponse
    def broken = { id: "x", name: "Lamp", price: 1.0 }

    Get "/search"
    Output [ItemResponse]
    Params filters: Query[Filters]
    def search(filters:) = Array.new(filters.ids.size) { |i| { id: filters.ids[i], name: filters.q || "any", price: filters.limit.to_f } }

    Post "/notes"
    Output Note, status: 201
    Params note: Body[Note]
    def note(note:) = note

    Get "/created"
    Output CreateItem
    # String or Symbol keys, nested objects
    def created = { "name" => "Desk", price: 3, size: Size.new(w: 1, h: 2) }
  end
end

RSpec.describe "Model classes as models" do
  let(:app) { build(ModelSpec::ItemsEndpoint) }

  before { ModelSpec::ItemResponse.validations = 0 }

  it "builds instances from JSON bodies, with the class's own (lax) rules" do
    created = request(app, :post, "/items", json: { name: "Lamp", price: "12.5", size: { w: 1, h: 2 } })
    expect([created.status, body_of(created)]).to eq([201, { "id" => 1, "name" => "Lamp", "price" => 12.5 }])
    invalid = request(app, :post, "/items", json: { name: "", price: "x", size: { w: 0, h: 1 }, extra: true })
    expect(invalid.status).to eq(422)
    expect(body_of(invalid)["detail"].map { |d| [d["loc"], d["type"]] }).to eq([
                                                                                 [%w[body name], "string_too_short"], [%w[body price], "float_parsing"], [%w[body size w], "greater_than"],
                                                                                 [%w[body extra], "extra_forbidden"]
                                                                               ])
    expect(body_of(invalid)["detail"][2]["ctx"]).to eq("gt" => 0)
  end

  it "builds query models from text" do
    found = request(app, :get, "/search?q=lamp&limit=3&ids=4&ids=5")
    expect(body_of(found).map { |item| [item["id"], item["price"]] }).to eq([[4, 3.0], [5, 3.0]])
    expect(body_of(request(app, :get, "/search?limit=99"))["detail"].map { |d| [d["loc"], d["type"]] })
      .to eq([[%w[query limit], "less_than_equal"]]) # model field constraints need no validation plugin
  end

  it "dumps a returned instance without validating it again, and reads application objects through declared readers" do
    expect(body_of(request(app, :get, "/items/3"))).to eq("id" => 3, "name" => "Lamp", "price" => 2.5)
    expect(ModelSpec::ItemResponse.validations).to eq(1) # once, when the action built it
    expect(body_of(request(app, :post, "/items", json: { name: "Desk", price: 1 }))).to eq("id" => 1, "name" => "Desk", "price" => 1.0)
    expect(ModelSpec::ItemResponse.validations).to eq(2) # the Struct is read and validated
    expect(body_of(request(app, :get, "/created"))).to eq("name" => "Desk", "price" => 3.0, "tags" => [], "size" => { "w" => 1, "h" => 2 })
  end

  it "answers output validation failures with 500, never 422" do
    errors = StringIO.new
    response = request(app, :get, "/broken", env: { "rack.errors" => errors })
    expect(response.status).to eq(500)
    expect(errors.string).to include("ResponseValidationError", "id Input should be a valid integer")
    expect { request(build(ModelSpec::ItemsEndpoint, strict: true), :get, "/broken") }.not_to raise_error
  end

  it "documents models as components, nested ones by reference, and splits input and output schemas that differ" do
    doc = app.openapi
    expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
    schemas = doc.dig("components", "schemas")
    expect(schemas.keys).to include("ModelSpec.CreateItemInput", "ModelSpec.DimensionsInput", "ModelSpec.ItemResponse",
                                    "ModelSpec.NoteInput", "ModelSpec.NoteOutput")
    expect(schemas.dig("ModelSpec.CreateItemInput", "properties", "size"))
      .to eq("anyOf" => [{ "$ref" => "#/components/schemas/ModelSpec.DimensionsInput" }, { "type" => "null" }], "title" => "Size", "default" => nil)
    expect(schemas.dig("ModelSpec.CreateItemInput", "additionalProperties")).to be(false)
    expect(schemas.dig("ModelSpec.NoteInput", "required")).to eq(%w[text])
    expect(schemas.dig("ModelSpec.NoteOutput", "required")).to eq(%w[text pinned])
    note = doc.dig("paths", "/notes", "post")
    expect(note.dig("requestBody", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/ModelSpec.NoteInput")
    expect(note.dig("responses", "201", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/ModelSpec.NoteOutput")
    params = doc.dig("paths", "/search", "get", "parameters")
    expect(params.map { |p| [p["name"], p["required"], p.dig("schema", "type")] }).to eq([["q", false, %w[string null]], ["limit", false, "integer"], ["ids", false, "array"]])
  end

  it "keeps runtime and documents in agreement" do
    doc = app.openapi
    response_schema = JSONSchemer.openapi(doc).ref("#/components/schemas/ModelSpec.ItemResponse")
    expect(response_schema.valid?(body_of(request(app, :get, "/items/3")))).to be(true)
    input_schema = JSONSchemer.openapi(doc).ref("#/components/schemas/ModelSpec.CreateItemInput")
    [{ "name" => "a", "price" => 1 }, { "name" => "", "price" => 1 }, { "name" => "a", "price" => 1, "x" => 1 }, { "price" => 1 }].each do |input|
      accepted = request(app, :post, "/items", json: input).status == 201
      expect(input_schema.valid?(input)).to eq(accepted), input.inspect
    end
  end

  it "handles recursive models and lists of models in bodies, in requests and in components" do
    trees = build(ModelSpec::TreesEndpoint)
    response = request(trees, :post, "/trees", json: { tree: { name: "a", children: [{ name: "b" }] }, more: [{ name: "c" }] })
    expect(body_of(response)).to eq([{ "name" => "a", "children" => [{ "name" => "b", "children" => [] }] }, { "name" => "c", "children" => [] }])
    invalid = request(trees, :post, "/trees", json: { tree: { name: "a", children: [{ name: 1 }] }, more: [{}] })
    expect(body_of(invalid)["detail"].map { |d| d["loc"] }).to eq([%w[body tree children] + [0, "name"], ["body", "more", 0, "name"]])
    doc = trees.openapi
    expect(JSONSchemer.openapi(doc).validate.to_a).to eq([])
    schemas = doc.dig("components", "schemas")
    expect(schemas.dig("ModelSpec.TreeInput", "properties", "children", "items")).to eq("$ref" => "#/components/schemas/ModelSpec.TreeInput")
    expect(schemas.dig("Body_create_trees_post", "properties", "more", "items")).to eq("$ref" => "#/components/schemas/ModelSpec.TreeInput")
  end

  it "rejects models declared with keys: :symbol when the app is built" do
    symbols = Class.new { include Adornment::Model[keys: :symbol] }
    symbols.Field(Integer)
    symbols.attr_reader(:id)
    stub_const("SymbolsIn", symbols)
    expect { build(endpoint { Post "/s"; Output nil, status: 204; Params s: R::Parameters::Body[SymbolsIn]; define_method(:s) { |s:| nil } }) }
      .to raise_error(R::RegistryError, /SymbolsIn: adornment-api reads models with String keys/)
  end

  it "keeps third-party adapters working beside models" do
    adapter = Class.new do
      def self.handles?(schema) = schema.is_a?(Hash) && schema[:custom]
      def initialize(_schema) = nil
      def validate(input) = R::Schema::Result.new(value: input.transform_keys(&:to_sym), issues: [])
      alias_method :dump, :validate
      def json_schema(_label = nil) = { "type" => "object" }
      def default_name = "Custom"
      def identity = self.class
    end
    R::Schema.register(Hash, adapter)
    custom = { custom: true }
    app = build(endpoint do
      Get "/c"
      Output custom
      define_method(:c) { { "a" => 1 } } # a plain Hash, never a model instance
    end)
    expect(body_of(request(app, :get, "/c"))).to eq("a" => 1)
  ensure
    R::Schema.instance_variable_set(:@adapters, R::Schema.adapters.except(Hash).freeze)
  end
end
