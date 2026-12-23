# frozen_string_literal: true

# Behaviour that once went wrong at the edges between parts: what the framework reads besides the
# parameters, whole-body locations, reserved component names, OneOf instances, challenges and the
# docs routes.
module RegressionsSpec
  QUERY_KEY = Adornment::API::Security::APIKeyQuery.new(name: "api_key")
  BASIC = Adornment::API::Security::HTTPBasic.new(realm: 'my "realm" \\ here')

  class Filters
    include Adornment::Model[extra: :forbid]

    Field Integer, default: 10
    attr_reader :limit
  end

  class PersonResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "people"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end

  class ItemIn
    include Adornment::Model[]

    Field String
    attr_reader :name
  end

  class Out
    include Adornment::Model[]

    Field Adornment::Model::Any
    attr_reader :v
  end

  class Cat
    include Adornment::Model[]

    Field String
    attr_reader :name
  end

  class Dog
    include Adornment::Model[]

    Field String
    attr_reader :name

    Field Integer
    attr_reader :bark_volume
  end

  class Animal
    include Adornment::Model[]

    Field String
    attr_reader :name
  end

  class Puppy < Animal
    Field Integer
    attr_reader :age
  end

  # Defined where self is main, which cannot be shared.
  TOP_LEVEL_FACTORY = TOPLEVEL_BINDING.eval("-> { 1 }")

  class ReadsEndpoint
    include Adornment::API::Endpoint

    Get "/people"
    Output JSONAPI[[PersonResponse]], selection: true
    Params f: Query[Filters]
    def people(f:) = [{ id: f.limit, name: "a" }]

    Get "/keyed"
    Output Out
    Params f: Query[Filters], key: Security[QUERY_KEY]
    def keyed(f:, key:) = { v: [f.limit, key] }

    Get "/plain"
    Output JSONAPI[[PersonResponse]]
    Params q: Query[Optional[String], default: nil]
    def plain(q:) = []

    Post "/items"
    Output Out
    Params items: Body[List[ItemIn]]
    def items(items:) = { v: items.size }

    Post "/count"
    Output Out
    Params n: Body[Integer]
    def count(n:) = { v: n }

    Get "/pet"
    Output OneOf[Cat, Dog]
    def pet = Dog.new(name: "Rex", bark_volume: 11)

    Get "/animal"
    Output OneOf[Animal, Puppy]
    def animal = Puppy.new(name: "Rex", age: 1)

    Get "/selected"
    Output JSONAPI[[PersonResponse]], selection: true
    def selected = []

    Get "/basic"
    Output Out
    Params credentials: Security[BASIC]
    def basic(credentials:) = { v: credentials.username }
  end

  class Measure
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :n

    Field Float, default: 1.0
    attr_reader :f
  end

  class MeasuresEndpoint
    include Adornment::API::Endpoint

    Post "/measure"
    Output Out
    Params measure: Body[Measure]
    def measure(measure:) = { v: measure.n }

    Post "/list"
    Output Out
    Params list: Body[List[Float]]
    def list(list:) = { v: list }
  end
end

RSpec.describe "Request and document edge cases" do
  let(:app) { build(RegressionsSpec::ReadsEndpoint) }
  let(:json_api_app) { build(RegressionsSpec::ReadsEndpoint, error_renderer: :json_api) }

  def malformed_query(app, path, query) = request(app, :get, path, env: { "QUERY_STRING" => query })

  it "answers a malformed query string on a JSON:API selection endpoint with the parameters' 422" do
    %w[q=%zz include=a%zz fields[people]=name%zz].each do |query|
      %w[/people /plain].each do |path|
        response = malformed_query(app, path, query)
        expect(response.status).to eq(422), "#{path}?#{query}"
        expect(body_of(response)["detail"]).to match([include("loc" => ["query"], "type" => "query_invalid")]), "#{path}?#{query}"
      end
    end
    expect(app.openapi.dig("paths", "/selected", "get", "responses")).to include("400", "422")
  end

  it "answers an include or fields that is not UTF-8 text with the 400 of an unknown relationship or member" do
    [app, json_api_app].each do |selected|
      { "include=%ff" => "include must be UTF-8 text", "include=friends,bos%ffs" => "include must be UTF-8 text",
        "fields[people]=%ff" => "fields[people] must be UTF-8 text", "fields[%ff]=name" => "fields: a resource type must be UTF-8 text" }.each do |query, message|
        response = malformed_query(selected, "/selected", query)
        body = body_of(response)
        expect([response.status, body["message"] || body.dig("errors", 0, "detail")]).to eq([400, message]), query
      end
      expect(malformed_query(selected, "/selected", "other%ff=1&fields[people]=name").status).to eq(200) # not a selection's name
    end
  end

  it "answers a validation error with 422 under every renderer, also for a number JSON cannot repeat" do
    post = -> (renderer, path, body) { request(build(RegressionsSpec::MeasuresEndpoint, error_renderer: renderer), :post, path, json: body) }
    { ["/measure", '{"n": 1, "f": 1e400}'] => "Infinity", ["/measure", '{"n": {"a": -1e400}}'] => nil, # an object is not repeated
      ["/list", "[1e400]"] => "Infinity" }.each do |(path, body), input|
      plain = post.call(:default, path, body)
      expect([plain.status, body_of(plain)["detail"].size]).to eq([422, 1]), body
      typed = post.call(:json_api, path, body)
      expect([typed.status, body_of(typed).dig("errors", 0, "meta", "input")]).to eq([422, input]), body
    end
  end

  it "gives a whole-query-string failure no JSON:API source parameter" do
    response = malformed_query(json_api_app, "/plain", "q=%zz")
    error = body_of(response).dig("errors", 0)
    expect([response.status, error.dig("meta", "type")]).to eq([422, "query_invalid"])
    expect(error).not_to have_key("source")
  end

  it "does not hand a forbid query model the names a JSON:API selection or a security scheme reads" do
    response = request(app, :get, "/people?limit=1&fields[people]=name&include=")
    expect(response.status).to eq(200), response.body
    expect(body_of(request(app, :get, "/keyed?limit=2&api_key=s3cret"))).to eq("v" => [2, "s3cret"])
    expect(body_of(request(app, :get, "/keyed?limit=2&api_key=k&other=1")).dig("detail", 0, "loc")).to eq(%w[query other])
  end

  it "locates errors of a single list or scalar Body at the body itself" do
    response = request(app, :post, "/items", json: [{ name: "a" }, { name: 1 }])
    expect(body_of(response).dig("detail", 0, "loc")).to eq(["body", 1, "name"])
    expect(body_of(request(app, :post, "/count", json: "x")).dig("detail", 0, "loc")).to eq(["body"])
    pointer = body_of(request(json_api_app, :post, "/items", json: [{ name: "a" }, { name: 1 }])).dig("errors", 0, "source", "pointer")
    expect(pointer).to eq("/1/name")
  end

  it "keeps the framework's component names when a model has one of them" do
    model = Class.new do
      include Adornment::Model[]

      Field String
      attr_reader :reason
    end
    stub_const("ValidationError", model)
    checks = endpoint do
      Post "/check"
      Output model
      Params q: R::Parameters::Query[String]
      def check(q:) = { reason: q }
    end
    doc = build(checks).openapi
    schemas = doc.dig("components", "schemas")
    expect(schemas.fetch("ValidationError")).to eq(Adornment::API::OpenAPI::VALIDATION_ERROR)
    ref = doc.dig("paths", "/check", "post", "responses", "200", "content", "application/json", "schema", "$ref")
    expect(ref).to match(%r{\A#/components/schemas/ValidationError_\d+\z})
    expect(schemas.fetch(ref.split("/").last).fetch("properties")).to have_key("reason")
  end

  it "renders an instance of a OneOf member as that member, the closest one for a subclass" do
    expect(body_of(request(app, :get, "/pet"))).to eq("name" => "Rex", "bark_volume" => 11)
    expect(body_of(request(app, :get, "/animal"))).to eq("name" => "Rex", "age" => 1)
  end

  it "says where to write a default factory whose self cannot be shared" do
    expect { R::Parameters::Query[Integer, default: RegressionsSpec::TOP_LEVEL_FACTORY] }
      .to raise_error(ArgumentError, /write the factory in a class or module body: its self \(main\) cannot be shared/)
  end

  it "quotes the Basic realm as an RFC 9110 quoted-string" do
    expect(request(app, :get, "/basic").headers["www-authenticate"]).to eq('Basic realm="my \"realm\" \\\\ here"')
  end

  it "answers other methods on the docs routes with a 405 that allows GET and HEAD" do
    response = request(app, :post, "/docs")
    expect([response.status, response.headers["allow"]]).to eq([405, "GET, HEAD"])
    expect(request(app, :delete, "/openapi.json").status).to eq(405)
    expect(request(app, :get, "/docs").status).to eq(200)
  end

  it "maps a reloaded error class's exception once, with the reloaded class" do
    define = lambda do |message|
      RegressionsSpec.send(:remove_const, :ReloadedError) if RegressionsSpec.const_defined?(:ReloadedError, false)
      RegressionsSpec.const_set(:ReloadedError, Class.new(R::HTTPError) do
        status 409
        from(ArgumentError) { |_| { detail: message } }
      end)
    end
    replaced = define.call("old") # kept alive, as a replaced class is until the next GC
    define.call("new")
    raising = endpoint do
      Get "/reloaded"
      Output nil, status: 204
      Raises ArgumentError # found among every `from` there is: the replaced class's is not one of them
      def show = raise(ArgumentError)
    end
    response = request(build(raising), :get, "/reloaded")
    expect([response.status, body_of(response)["message"], replaced.name]).to eq([409, "new", "RegressionsSpec::ReloadedError"])
  ensure
    RegressionsSpec.send(:remove_const, :ReloadedError) if RegressionsSpec.const_defined?(:ReloadedError, false)
  end

  it "serves the app's own routes for other methods on the docs paths" do
    out = RegressionsSpec::Out
    own = endpoint do
      Post "/docs"
      Output out
      def create = { v: "own" }

      Delete "/{slug}"
      Output out
      Params slug: R::Parameters::Path[String]
      def remove(slug:) = { v: slug }
    end
    app = build(own)
    expect(body_of(request(app, :post, "/docs"))).to eq("v" => "own")
    expect(body_of(request(app, :delete, "/docs"))).to eq("v" => "docs")
    expect(request(app, :get, "/docs").headers["content-type"]).to start_with("text/html")
    response = request(app, :put, "/docs")
    expect([response.status, response.headers["allow"]]).to eq([405, "DELETE, GET, HEAD, POST"])
    expect(request(app, :put, "/openapi.json").headers["allow"]).to eq("DELETE, GET, HEAD")
  end
end
