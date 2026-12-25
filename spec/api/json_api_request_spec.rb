# frozen_string_literal: true

require "json_schemer"

# `Body[JSONAPI[Resource]]`: JSON:API documents read into resource classes; and what typed
# documents need around them: fields named outside Ruby, nested query objects, media types.
module JSONAPIRequestSpec
  class ServiceIn
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "service", id_attribute: true]

    Field Optional[AnyOf[String, Integer]], default: Unset
    attr_reader :id

    Field Integer, ge: 0, default: Unset
    attr_reader :service_percentage
  end

  class OfficeIn
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "office"]

    Field Optional[String], default: Unset
    attr_reader :id

    Field String
    attr_reader :office_name

    Field Optional[String], default: Unset
    attr_reader :break_start

    Field List[ServiceIn], default: Unset
    attr_reader :services
  end

  class Operators
    include Adornment::Model[extra: :forbid]

    Field String, default: Unset
    attr_reader :eq
  end

  class Filters
    include Adornment::Model[extra: :forbid]

    Field AnyOf[String, Operators], default: Unset
    attr_reader :is_active

    Field AnyOf[String, Operators], key: "services.id", default: Unset
    attr_reader :services_id
  end

  class IndexQuery
    include Adornment::Model[]

    Field Filters, default: Unset
    attr_reader :q

    Field Integer, default: 10
    attr_reader :per_page
  end

  class Row
    include Adornment::Model[]

    Field String
    attr_reader :office_name
  end

  class OfficesEndpoint
    include Adornment::API::Endpoint

    class << self
      attr_accessor :seen
    end

    Post "/offices"
    Output JSONAPI[OfficeIn], status: 201
    Params office: Body[JSONAPI[OfficeIn]]
    def create(office:) = self.class.seen = office

    Post "/lenient"
    Output nil, status: 204
    Params office: Body[JSONAPI[OfficeIn, lenient: true]]
    def lenient(office:)
      self.class.seen = office
      nil
    end

    Post "/optional"
    Output nil, status: 204
    Params office: Body[Optional[JSONAPI[OfficeIn]], default: nil]
    def optional(office:)
      self.class.seen = office
      nil
    end

    Get "/offices"
    Output [Row], type: "application/vnd.api+json"
    Params query: Query[IndexQuery, casing: :kebab]
    def index(query:)
      self.class.seen = query
      [{ office_name: "Main" }]
    end
  end
end

RSpec.describe "JSON:API request documents" do
  def app(**options)
    Class.new(Adornment::API::App[error_renderer: :json_api, strict: true, casing: :kebab, **options]) { mount JSONAPIRequestSpec::OfficesEndpoint }.new
  end

  let(:client) { Rack::MockRequest.new(app) }
  let(:document) do
    { data: { id: "7", type: "office", attributes: { "office-name" => "Main", "break-start" => nil },
              relationships: { services: { data: [{ type: "service", id: "5" }, { type: "service", id: "6" }] } } },
      included: [{ type: "service", id: "5", attributes: { "service-percentage" => 10 } }] }
  end

  def post(path, body, type = "application/vnd.api+json")
    response = client.post(path, "CONTENT_TYPE" => type, input: JSON.generate(body))
    [response.status, response.body.empty? ? nil : JSON.parse(response.body)]
  end

  def seen = JSONAPIRequestSpec::OfficesEndpoint.seen

  # A document of an office with these members, and one with this `services` relationship object.
  def office(**members) = { data: { type: "office", attributes: { "office-name" => "Main" }, **members } }
  def services(object) = office(relationships: { services: object })

  it "reads the id, the attributes and the related resources, included or not" do
    status, body = post("/offices", document)
    expect(status).to eq(201)
    expect(seen.to_h).to eq(id: "7", office_name: "Main", break_start: nil, services: [{ id: "5", service_percentage: 10 }, { id: "6" }])
    expect(body.dig("data", "attributes")).to eq("office-name" => "Main", "break-start" => nil)
  end

  it "tells an attribute that was not sent from one sent as null" do
    post("/offices", { data: { type: "office", attributes: { "office-name" => "Main" } } })
    expect([seen.id, seen.break_start, seen.services]).to all(eq(Adornment::Model::Unset))
  end

  it "locates a place an action names: an attribute, the id, a relationship or one of its links" do
    adapter = Adornment::API::JSONAPI::RequestAdapter.new(Adornment::API::JSONAPI[JSONAPIRequestSpec::OfficeIn])
    expect([[:office_name], [:id], [:services], [:services, 1], [:services, 1, :service_percentage]].map { |rest| adapter.locate(rest) })
      .to eq([%w[data attributes office_name], %w[data id], %w[data relationships services], ["data", "relationships", "services", "data", 1], nil])
    expect(adapter.with_casing(:kebab).locate([:break_start])).to eq(%w[data attributes break-start])
    expect(adapter.locate([])).to eq([]) # the document itself
  end

  it "locates errors in the document, all of them at once" do
    document[:included][0][:attributes]["service-percentage"] = -1
    document[:data][:attributes] = { "break-start" => 5 }
    status, body = post("/offices", document)
    expect(status).to eq(422)
    expect(body["errors"].map { |error| [error["detail"], error.dig("source", "pointer")] }).to contain_exactly(
      ["Field required", nil],
      ["Input should be a valid string", "/data/attributes/break-start"],
      ["Input should be greater than or equal to 0", "/included/0/attributes/service-percentage"]
    )
  end

  describe "a document of the wrong shape" do
    # The detail and the pointer of the only error of this document.
    def error_of(body)
      status, answer = post("/offices", body)
      expect([status, answer["errors"].size]).to eq([422, 1])
      [answer.dig("errors", 0, "detail"), answer.dig("errors", 0, "source", "pointer")]
    end

    not_an_object = "Input should be a valid dictionary or object to extract fields from"
    not_a_list = "Input should be a valid list"

    it "is refused without data, or without its type" do
      expect(error_of({})).to eq(["Field required", nil])
      expect(error_of({ data: { attributes: { "office-name" => "Main" } } })).to eq(["Field required", nil])
      expect(error_of(office(type: "shop"))).to eq(["Input should be 'office'", "/data/type"])
    end

    it "is refused where an object or a list is expected" do
      expect(error_of({ data: [] })).to eq([not_an_object, "/data"])
      expect(error_of(office(relationships: 1))).to eq([not_an_object, "/data/relationships"])
      expect(error_of(services([]))).to eq([not_an_object, "/data/relationships/services"])
      expect(error_of(services({ data: {} }))).to eq([not_a_list, "/data/relationships/services/data"])
      expect(error_of(office.merge(included: {}))).to eq([not_a_list, "/included"])
      expect(error_of(office.merge(included: [1]))).to eq([not_an_object, "/included/0"])
    end

    it "is refused at the link that names no service" do
      service = { type: "service", id: "5" }
      expect(error_of(services({ data: [service, 1] }))).to eq([not_an_object, "/data/relationships/services/data/1"])
      expect(error_of(services({ data: [service, { type: "office", id: "5" }] })))
        .to eq(["Input should be 'service'", "/data/relationships/services/data/1/type"])
      expect(error_of(services({ data: [service, nil] }))).to match([/\AInput should be a valid dictionary/, "/data/relationships/services/data/1"])
    end

    it "is refused once for each resource that included repeats" do
      included = %w[1 2 1 2 1].map { |id| { type: "service", id: id } }
      status, answer = post("/offices", office.merge(included: included))
      expect([status, answer["errors"].map { |error| error.dig("source", "pointer") }]).to eq([422, %w[/included/2 /included/3]])
    end
  end

  it "tells an empty relationship from one without data, which changes nothing" do
    expect(post("/offices", services({ data: [] })).first).to eq(201)
    expect(seen.services).to eq([])
    expect(post("/offices", services({ meta: {} })).first).to eq(201)
    expect(seen.services).to eq(Adornment::Model::Unset)
  end

  it "with lenient: true takes any type and every included resource of the relationship's type" do
    document[:data][:type] = "offices"
    document[:data].delete(:relationships)
    expect(post("/lenient", document).first).to eq(204)
    expect(seen.services.map(&:to_h)).to eq([{ id: "5", service_percentage: 10 }])
  end

  it "may be optional" do
    expect(client.post("/optional").status).to eq(204)
    expect(seen).to be_nil
    post("/optional", document)
    expect(seen.office_name).to eq("Main")
  end

  it "takes one resource class" do
    body = Adornment::API::Parameters::Body
    list = Adornment::API::JSONAPI[[JSONAPIRequestSpec::OfficeIn]]
    expect { body[list] }.to raise_error(ArgumentError, /holds one resource/)
    expect(body[Adornment::API::JSONAPI[JSONAPIRequestSpec::OfficeIn]].inspect).to include("JSONAPI[")
  end

  it "answers media types with parameters unless json_api_negotiation: is off" do
    type = "application/vnd.api+json; charset=utf-8"
    expect(post("/offices", document, type).first).to eq(415)
    off = Rack::MockRequest.new(app(json_api_negotiation: false))
    expect(off.post("/offices", "CONTENT_TYPE" => type, input: JSON.generate(document)).status).to eq(201)
    expect(off.post("/lenient", "CONTENT_TYPE" => type, input: JSON.generate(document)).status).to eq(204)
  end

  it "answers 415 where it only reads a document, and leaves Accept alone there" do
    type = "application/vnd.api+json; charset=utf-8"
    %w[/lenient /optional].each do |path|
      expect(post(path, document, type).first).to eq(415)
      accepted = client.post(path, "CONTENT_TYPE" => "application/vnd.api+json", "HTTP_ACCEPT" => type, input: JSON.generate(document))
      expect(accepted.status).to eq(204)
    end
  end

  describe "Query[Model] with a nested model" do
    def index(query)
      response = client.get("/offices?#{query}")
      [response.status, JSON.parse(response.body), response.content_type]
    end

    it "reads q[name]=value and q[name][operator]=value, and writes the declared media type" do
      expect(index("q[is-active][eq]=true&q[services.id]=4&per-page=3")).to eq([200, [{ "office-name" => "Main" }], "application/vnd.api+json"])
      expect(JSONAPIRequestSpec::IndexQuery.cased(:kebab).to_wire(seen)).to eq("q" => { "is-active" => { "eq" => "true" }, "services.id" => "4" }, "per-page" => 3)
      index("")
      expect(JSONAPIRequestSpec::IndexQuery.cased(:kebab).to_wire(seen)).to eq("per-page" => 10)
    end

    it "refuses unknown names and a value that is no object" do
      expect(index("q[other]=1").first).to eq(422)
      expect(index("q=1").first).to eq(422)
    end
  end

  it "keeps the routes of an endpoint whose Params name a class built for the first time" do
    late = Class.new do
      include Adornment::Model[]

      Field Adornment::Model::AnyOf[String, Integer]
      attr_reader :value
    end
    endpoint = Class.new do
      include Adornment::API::Endpoint

      Get "/late"
      Output nil, status: 204
      Params query: Adornment::API::Parameters::Query[late]
      def show(query:) = nil
    end
    expect(endpoint.annotated_with(Adornment::API::Get).keys).to eq([:show])
  end

  describe "Output AnyOf[JSONAPI[...], JSONAPI[...]]" do
    let(:endpoint) do
      stub_const("FullOffice", resource("office") { |klass| klass.class_eval("Field String\nattr_reader :name\nField String\nattr_reader :hours") })
      stub_const("CompactOffice", resource("office-compact") { |klass| klass.class_eval("Field String\nattr_reader :name") })
      Class.new do
        include Adornment::API::Endpoint

        class << self
          attr_accessor :answer
        end
        Get "/views"
        Output Adornment::API::AnyOf[Adornment::API::JSONAPI[[FullOffice]], Adornment::API::JSONAPI[[CompactOffice]]]
        def index = self.class.answer

        Get "/view"
        Output Adornment::API::AnyOf[Adornment::API::JSONAPI[FullOffice], Adornment::API::JSONAPI[CompactOffice]]
        def show = self.class.answer
      end
    end
    let(:client) do
      mounted = endpoint
      Rack::MockRequest.new(Class.new(Adornment::API::App[strict: true]) { mount mounted }.new)
    end

    def resource(type)
      klass = Class.new do
        include Adornment::Model[]
        include Adornment::API::JSONAPI::Resource[type: type]

        Field Integer
        attr_reader :id
      end
      yield klass
      klass
    end

    def types(answer)
      endpoint.answer = answer
      JSON.parse(client.get("/views").body)["data"].map { |each| each["type"] }
    end

    it "writes the document that accepts the data, an instance's own one first" do
      expect(types([{ id: 1, name: "A", hours: "9" }])).to eq(["office"])
      expect(types([{ id: 1, name: "A" }])).to eq(["office-compact"])
      expect(types([CompactOffice.new(id: 1, name: "A")])).to eq(["office-compact"])
      expect(types(Adornment::API::JSONAPI::Response.new(data: [{ id: 1, name: "A" }]))).to eq(["office-compact"])
      expect(types([])).to eq([])
      endpoint.answer = CompactOffice.new(id: 1, name: "A")
      expect(JSON.parse(client.get("/view").body).dig("data", "type")).to eq("office-compact")
    end

    it "answers data that no document accepts as a server error" do
      endpoint.answer = [{ id: 1 }]
      errors = StringIO.new
      expect(client.get("/views", "rack.errors" => errors).status).to eq(500)
      expect(errors.string).to include("matches none of 2 AnyOf documents")
    end

    it "documents each of them" do
      content = JSON.parse(client.get("/openapi.json").body).dig("paths", "/views", "get", "responses", "200", "content")
      expect(content.dig("application/vnd.api+json", "schema", "anyOf").size).to eq(2)
    end
  end

  it "reads the text of a Date and a Time in a mode: :strict resource, as any JSON body does" do
    visit = stub_const("VisitIn", Class.new do
      include Adornment::Model[mode: :strict]
      include Adornment::API::JSONAPI::Resource[type: "visit"]

      Field Adornment::Model::Optional[String], default: nil
      attr_reader :id

      Field Date
      attr_reader :starts_on
    end)
    adapter = Adornment::API::JSONAPI::RequestAdapter.new(Adornment::API::JSONAPI[visit], :kebab)
    document = -> (day) { { "data" => { "type" => "visit", "attributes" => { "starts-on" => day } } } }
    expect(adapter.validate(document.call("2026-10-25")).value.starts_on).to eq(Date.new(2026, 10, 25))
    expect(adapter.validate(document.call("soon")).issues.map { |issue| [issue.type, issue.path] }).to eq([["date_parsing", %i[data attributes starts-on]]])
  end

  describe "OpenAPI" do
    let(:openapi) { JSON.parse(client.get("/openapi.json").body) }

    it "describes the request document and is a valid 3.1 document" do
      expect(JSONSchemer.openapi(openapi).valid?).to be(true)
      content = openapi.dig("paths", "/offices", "post", "requestBody", "content")
      expect(content.keys).to eq(["application/vnd.api+json"])
      data = schema(content.dig("application/vnd.api+json", "schema")).dig("properties", "data")
      expect(data.dig("properties", "type")).to eq("const" => "office")
      expect(data.dig("properties", "attributes", "properties").keys).to eq(%w[office-name break-start])
      expect(data.dig("properties", "attributes", "required")).to eq(["office-name"])
      expect(data.dig("properties", "relationships", "properties").keys).to eq(["services"])
    end

    it "describes linkage as type and id, and lists in included the related resources that carry data" do
      document = schema(openapi.dig("paths", "/offices", "post", "requestBody", "content", "application/vnd.api+json", "schema"))
      linkage = document.dig("properties", "data", "properties", "relationships", "properties", "services", "properties", "data", "items")
      expect(linkage).to eq("type" => "object", "properties" => { "type" => { "const" => "service" }, "id" => { "type" => "string" } },
                            "required" => %w[type id])
      expect(document.dig("properties", "included", "items", "$ref")).to end_with("ServiceInRequestResource") # it has attributes
    end

    it "documents resource ids as Strings, whatever the field reads them into" do
      service = openapi.dig("components", "schemas").values.find { |each| each["title"] == "ServiceInRequestResource" }
      expect(service.dig("properties", "id")).to eq("type" => %w[string null]) # AnyOf[String, Integer]
      document = schema(openapi.dig("paths", "/offices", "post", "requestBody", "content", "application/vnd.api+json", "schema"))
      expect(document.dig("properties", "data", "properties", "id")).to eq("type" => %w[string null], "title" => "Id") # Optional[String]: its own
    end

    it "describes nested query objects and the declared media type" do
      operation = openapi.dig("paths", "/offices", "get")
      expect(operation["parameters"].map { |parameter| parameter.values_at("name", "style") }).to eq([%w[q deepObject], ["per-page", nil]])
      expect(operation.dig("responses", "200", "content").keys).to eq(["application/vnd.api+json"])
    end

    def schema(reference) = reference["$ref"] ? openapi.dig("components", "schemas", reference["$ref"].split("/").last) : reference
  end
end
