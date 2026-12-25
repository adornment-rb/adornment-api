# frozen_string_literal: true

require "json_schemer"

# `Output JSONAPI[Resource]`: JSON:API 1.0 documents, media type rules and selection.
module JSONAPISpec
  class PersonResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "people"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end

  class ArticleResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title

    Field Optional[PersonResponse]
    attr_reader :author
  end

  class PageMeta
    include Adornment::Model[]

    Field Integer
    attr_reader :total

    Field Integer, default: 20
    attr_reader :per_page
  end

  class TagMeta
    include Adornment::Model[]

    Field Integer
    attr_reader :use_count
  end

  class TagResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "tags", meta: TagMeta]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :label
  end

  class PostResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "posts"]

    Field Integer
    attr_reader :id

    Field List[TagResponse]
    attr_reader :tags
  end

  # Declared meta: the document's and every tag's. `answer` is what the next request returns.
  class MetaEndpoint
    include Adornment::API::Endpoint

    class << self
      attr_accessor :answer
    end

    Get "/posts"
    Output JSONAPI[[PostResponse], meta: PageMeta], casing: :kebab
    def index = self.class.answer

    Get "/post"
    Output JSONAPI[PostResponse]
    def show = self.class.answer
  end

  ADA = { id: 9, name: "Ada" }.freeze
  ARTICLES = { 1 => { id: 1, title: "Annotations", author: ADA }, 2 => { id: 2, title: "Ruby", author: nil } }.freeze

  class ArticlesEndpoint
    include Adornment::API::Endpoint

    Get "/articles/{id}"
    Output JSONAPI[ArticleResponse], selection: true
    Params id: Path[Integer], request: Request
    def show(id:, request:)
      @selection = Adornment::API::JSONAPI.selection(request)
      ARTICLES.fetch(id)
    end

    Get "/articles"
    Output JSONAPI[[ArticleResponse], meta: PageMeta]
    def index = Adornment::API::JSONAPI::Response.new(data: ARTICLES.values, meta: { total: 2 }, include: "author")

    Get "/conflicting"
    Output JSONAPI[[ArticleResponse]]
    def conflicting
      [{ id: 3, title: "x", author: ADA }, { id: 4, title: "y", author: { id: 9, name: "Not Ada" } }].then do |data|
        Adornment::API::JSONAPI::Response.new(data: data, include: "author")
      end
    end

    Get "/none"
    Output JSONAPI[ArticleResponse]
    def none = nil
  end

  # The same resource model without the wrapper: an ordinary JSON output.
  class PlainArticlesEndpoint
    include Adornment::API::Endpoint

    Get "/plain/{id}"
    Output ArticleResponse
    Params id: Path[Integer]
    def show(id:) = ARTICLES.fetch(id)
  end
end

RSpec.describe "JSON:API outputs" do
  let(:app) { build(JSONAPISpec::ArticlesEndpoint) }

  it "answers a single-resource document with the JSON:API media type" do
    response = request(app, :get, "/articles/1")
    expect([response.status, response.headers["content-type"]]).to eq([200, "application/vnd.api+json"])
    expect(body_of(response)).to eq("data" => { "type" => "articles", "id" => "1", "attributes" => { "title" => "Annotations" },
                                                "relationships" => { "author" => { "data" => { "type" => "people", "id" => "9" } } } })
    expect(body_of(request(app, :get, "/none"))).to eq("data" => nil)
  end

  it "applies the request's include and fields, validated before the action runs" do
    response = request(app, :get, "/articles/1?include=author&fields[articles]=title&fields[people]=name")
    expect(body_of(response)).to eq(
      "data" => { "type" => "articles", "id" => "1", "attributes" => { "title" => "Annotations" } },
      "included" => [{ "type" => "people", "id" => "9", "attributes" => { "name" => "Ada" } }]
    )
    bad = request(app, :get, "/articles/1?include=comments")
    expect([bad.status, body_of(bad)["code"]]).to eq([400, "bad_request"])
    expect(body_of(request(app, :get, "/articles/1?fields[articles]=nope"))["message"]).to include("unknown member nope")
  end

  it "has no links: none is written, documented or accepted from the action" do
    expect { Adornment::API::JSONAPI::Response.new(data: [], links: { self: "/articles" }) }.to raise_error(ArgumentError, /links/)
    expect(JSON.generate(app.openapi)).not_to include('"links"')
    body = body_of(request(app, :get, "/articles/1?include=author"))
    expect([body, body["data"], body["data"]["relationships"]["author"], *body["included"]]).to all(satisfy { |object| !object.key?("links") })
  end

  it "serializes collections with document meta and the action's default include" do
    body = body_of(request(app, :get, "/articles"))
    expect(body["data"].map { |r| r["id"] }).to eq(%w[1 2])
    expect(body["included"]).to eq([{ "type" => "people", "id" => "9", "attributes" => { "name" => "Ada" } }])
    expect(body.slice("links", "meta")).to eq("meta" => { "total" => 2, "per_page" => 20 })
  end

  describe "declared meta" do
    let(:app) { build(JSONAPISpec::MetaEndpoint) }
    let(:post) { { id: 1, tags: [{ id: 7, label: "ruby" }] } }
    let(:tag_meta) { { "tags" => -> (tag) { { use_count: tag.id * 2 } } } }

    def answer(path: "/posts", **options)
      JSONAPISpec::MetaEndpoint.answer = Adornment::API::JSONAPI::Response.new(**options)
      errors = StringIO.new
      response = request(app, :get, path, env: { "rack.errors" => errors })
      [response.status, response.status == 200 ? body_of(response) : errors.string]
    end

    it "writes the document's and the resources' meta: fields in the casing, other keys as given" do
      status, body = answer(data: [post], meta: { total: 1, "next-cursor" => "b2", "debug" => { "ms" => 3 } }, resource_meta: tag_meta,
                            include: "tags")
      expect(status).to eq(200)
      expect(body["meta"]).to eq("total" => 1, "per-page" => 20, "next-cursor" => "b2", "debug" => { "ms" => 3 })
      expect(body["included"]).to eq([{ "type" => "tags", "id" => "7", "attributes" => { "label" => "ruby" }, "meta" => { "use-count" => 14 } }])
      expect(body["data"][0]).not_to have_key("meta") # posts declare none
      expect(body["data"][0]["relationships"]["tags"]).to eq("data" => [{ "type" => "tags", "id" => "7" }]) # relationships carry none
      instance = JSONAPISpec::PageMeta.new(total: 5, per_page: 2)
      expect(answer(data: [], meta: instance)).to eq([200, { "data" => [], "meta" => { "total" => 5, "per-page" => 2 } }])
    end

    it "answers meta that is missing, invalid, ambiguous or not declared as a server error" do
      expect(answer(data: [])).to match([500, /\(200\) meta is declared \(JSONAPISpec::PageMeta\) and must be given/])
      expect(answer(data: [], meta: { total: "many" })).to match([500, /\(200\) meta does not match its schema: total Input should be a valid integer/])
      expect(answer(data: [], meta: { total: 1, "per-page" => 3 })).to match([500, /per-page is the member of a declared field/])
      expect(answer(data: [], meta: { total: 1, "at" => Object.new })).to match([500, /must be a Hash of JSON values/])
      expect(answer(data: [post], meta: { total: 1 }, include: "tags")).to match([500, /tags meta is declared \(JSONAPISpec::TagMeta\) and must be given/])
      expect(answer(data: [post], meta: { total: 1 }).first).to eq(200) # not included: linkage only, no tag is written
    end

    it "answers meta a document or a resource does not declare as a server error" do
      expect(answer(path: "/post", data: post, meta: { total: 1 }))
        .to match([500, /returned meta, but the document declares none \(JSONAPI\[\.\.\., meta: Model\]\)/])
      JSONAPISpec::MetaEndpoint.answer = Adornment::API::JSONAPI::Response.new(data: { id: 1, tags: [] }, resource_meta: { "posts" => -> (_) { {} } })
      errors = StringIO.new
      expect(request(app, :get, "/post", env: { "rack.errors" => errors }).status).to eq(500)
      expect(errors.string).to include("posts meta was given, but JSONAPISpec::PostResponse declares none")
    end

    it "documents declared meta as required, and no meta elsewhere" do
      schemas = app.openapi.dig("components", "schemas")
      collection = schemas.fetch("JSONAPISpec.PostResponseKebabCollectionDocument")
      expect([collection["required"], collection.dig("properties", "meta", "$ref")]).to eq([%w[data meta], "#/components/schemas/JSONAPISpec.PageMeta"]) # only in kebab: no suffix
      expect(schemas.fetch("JSONAPISpec.PageMeta")).to include("properties" => include("per-page"), "required" => %w[total per-page])
      expect(schemas.fetch("JSONAPISpec.PostResponseDocument")["properties"].keys).to eq(%w[data included])
      tag = schemas.fetch("JSONAPISpec.TagResponseKebabResource") # tags are in two casings: one component each (the app's unsuffixed), meta too
      expect([tag["required"], tag.dig("properties", "meta", "$ref")]).to eq([%w[type id meta], "#/components/schemas/JSONAPISpec.TagMetaKebab"])
      expect(schemas.fetch("JSONAPISpec.TagMeta")["properties"].keys).to eq(["use_count"])
      post = schemas.fetch("JSONAPISpec.PostResponseResource")
      expect(post["properties"]).not_to have_key("meta")
      expect(post.dig("properties", "relationships", "properties", "tags")).to include("properties" => { "data" => anything }, "required" => ["data"])
      _, body = answer(data: [post_value = { id: 1, tags: [{ id: 7, label: "ruby" }] }], meta: { total: 1, "extra" => true },
                       resource_meta: tag_meta, include: "tags")
      expect(JSONSchemer.openapi(app.openapi).ref("#/components/schemas/JSONAPISpec.PostResponseKebabCollectionDocument").valid?(body)).to be(true), post_value.inspect
    end

    it "is declared with a Model class, and not on a request document" do
      expect { Adornment::API::JSONAPI[JSONAPISpec::PostResponse, meta: { total: Integer }] }
        .to raise_error(ArgumentError, "JSONAPI[meta:] takes a Model class (the meta's fields), got #{{ total: Integer }.inspect}")
      expect { Adornment::API::JSONAPI::Resource[type: "x", meta: "TagMeta"] }.to raise_error(ArgumentError, /Resource\[meta:\] takes a Model class/)
      expect { Adornment::API::Parameters::Body[Adornment::API::JSONAPI[JSONAPISpec::PostResponse, meta: JSONAPISpec::PageMeta]] }
        .to raise_error(ArgumentError, /meta: declares a response's meta; a request document's is not read/)
    end
  end

  it "answers two different representations of one resource as a server error" do
    errors = StringIO.new
    response = request(app, :get, "/conflicting", env: { "rack.errors" => errors })
    expect(response.status).to eq(500)
    expect(errors.string).to include("people:9 is reached with two different representations")
  end

  it "follows JSON:API 1.0 content negotiation" do
    type = "application/vnd.api+json"
    expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => type }).status).to eq(200)
    expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => "#{type}; ext=x" }).status).to eq(406)
    expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => "#{type}; ext=x, #{type}" }).status).to eq(200)
    expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => "#{type}; q=0.5" }).status).to eq(200)
    expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => "application/json" }).status).to eq(200)
    expect(request(app, :get, "/articles/1", env: { "CONTENT_TYPE" => "#{type}; charset=utf-8" }).status).to eq(415)
    expect(request(app, :get, "/articles/1", env: { "CONTENT_TYPE" => type }).status).to eq(200)
  end

  it "documents documents, resources, the selection parameters and the 400" do
    doc = app.openapi
    expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
    show = doc.dig("paths", "/articles/{id}", "get")
    expect(show.dig("responses", "200", "content").keys).to eq(["application/vnd.api+json"])
    expect(show.dig("responses", "200", "content", "application/vnd.api+json", "schema"))
      .to eq("$ref" => "#/components/schemas/JSONAPISpec.ArticleResponseDocument")
    expect(show["parameters"].map { |p| p.values_at("name", "in") }).to eq([%w[id path], %w[include query], %w[fields query]])
    # Swagger UI sends an object parameter filled with a sample of its schema: empty, nothing is narrowed
    expect(show["parameters"].last.slice("style", "example")).to eq("style" => "deepObject", "example" => {})
    expect(show["parameters"].last.dig("schema", "properties", "people")).to include("examples" => ["name"])
    expect(show["responses"].keys).to include("400")
    expect(doc.dig("paths", "/articles", "get", "responses", "200", "content", "application/vnd.api+json", "schema"))
      .to eq("$ref" => "#/components/schemas/JSONAPISpec.ArticleResponseCollectionDocument")
    expect(doc.dig("components", "schemas").keys).to include("JSONAPISpec.ArticleResponseResource", "JSONAPISpec.PersonResponseResource")
    validator = JSONSchemer.openapi(doc)
    %w[/articles/1 /articles /none].each do |path|
      schema = path == "/articles" ? "ArticleResponseCollectionDocument" : "ArticleResponseDocument"
      expect(validator.ref("#/components/schemas/JSONAPISpec.#{schema}").valid?(body_of(request(app, :get, path)))).to be(true), path
    end
  end

  it "leaves ordinary JSON outputs of resource models unaffected" do
    plain = build(JSONAPISpec::PlainArticlesEndpoint)
    response = request(plain, :get, "/plain/2?include=author&fields[articles]=title",
                       env: { "HTTP_ACCEPT" => "application/vnd.api+json; ext=x" })
    expect([response.status, response.headers["content-type"]]).to eq([200, "application/json"])
    expect(body_of(response)).to eq("id" => 2, "title" => "Ruby", "author" => nil)
    show = plain.openapi.dig("paths", "/plain/{id}", "get")
    expect(show.dig("responses", "200", "content").keys).to eq(["application/json"])
    expect(show["parameters"].map { |p| p["name"] }).to eq(["id"])
    expect(show["responses"].keys).not_to include("400")
  end

  it "describes the wrapper" do
    expect(Adornment::API::JSONAPI[JSONAPISpec::ArticleResponse].inspect).to eq("JSONAPI[JSONAPISpec::ArticleResponse]")
    expect(Adornment::API::JSONAPI[JSONAPISpec::ArticleResponse, lenient: true, meta: JSONAPISpec::PageMeta].to_s)
      .to eq("JSONAPI[JSONAPISpec::ArticleResponse, lenient: true, meta: JSONAPISpec::PageMeta]")
    many = Adornment::API::JSONAPI[[JSONAPISpec::ArticleResponse]]
    expect([many.schema, many.schema.frozen?]).to eq([[JSONAPISpec::ArticleResponse], true])
    expect(many).to eq(Adornment::API::JSONAPI[[JSONAPISpec::ArticleResponse]])
  end

  it "rejects the removed format: option at the declaration" do
    expect { endpoint { Output JSONAPISpec::ArticleResponse, format: :json_api } }.to raise_error(ArgumentError, /unknown keyword: :format/)
  end

  it "rejects JSON:API outputs that are not resources, nested documents, and selection without the wrapper" do
    plain = Models.build(v: Integer)
    article = JSONAPISpec::ArticleResponse
    problems = registry_problems do
      build(endpoint do
        Get "/a"
        Output R::JSONAPI[plain]
        define_method(:a) { nil }

        Get "/b"
        Output plain, selection: true
        define_method(:b) { nil }

        Get "/c"
        Output [R::JSONAPI[article]]
        define_method(:c) { nil }

        Get "/d"
        Output R::AnyOf[R::JSONAPI[article], plain]
        define_method(:d) { nil }

        Get "/e"
        Output R::JSONAPI[[article, article]]
        define_method(:e) { nil }
      end)
    end
    expect(problems).to include(a_string_matching(/#a: Output JSONAPI\[...\] takes a resource model class/),
                                a_string_matching(/#b: Output selection: applies to Output JSONAPI\[...\]/),
                                a_string_matching(/#c: Output 200: JSONAPI\[JSONAPISpec::ArticleResponse\] is a whole document/),
                                a_string_matching(/#d: AnyOf takes JSONAPI\[...\] documents or other schemas, not both/),
                                a_string_matching(/#e: Output JSONAPI\[...\] takes a resource model class/))
  end

  it "rejects options that do not apply, and a resource it cannot write" do
    article = JSONAPISpec::ArticleResponse
    broken = Class.new { include Adornment::Model[] } # a resource class without its id
    broken.include(R::JSONAPI::Resource[type: "broken"])
    problems = registry_problems do
      build(endpoint do
        Get "/a"
        Output R::JSONAPI[article], selection: "yes"
        define_method(:a) { nil }

        Get "/b"
        Output R::AnyOf[R::JSONAPI[article], R::JSONAPI[[article]]], selection: true, type: "application/json"
        define_method(:b) { nil }

        Get "/c"
        Output R::AnyOf[R::JSONAPI[article], R::JSONAPI[broken]]
        define_method(:c) { nil }
      end)
    end
    expect(problems).to contain_exactly("TestEndpoint#a: Output selection: must be true or false",
                                        "TestEndpoint#b: Output selection: applies to one JSONAPI[...], not to an AnyOf",
                                        "TestEndpoint#b: Output type: does not apply to JSONAPI[...]",
                                        a_string_ending_with("the resource id field id is not a field of #{broken.inspect}"))
  end

  it "answers a collection that is no Array as a server error" do
    app = build(endpoint do
      Get "/articles"
      Output R::JSONAPI[[JSONAPISpec::ArticleResponse]]
      define_method(:index) { JSONAPISpec::ARTICLES }
    end)
    errors = StringIO.new
    expect(request(app, :get, "/articles", env: { "rack.errors" => errors }).status).to eq(500)
    expect(errors.string).to include("returned Hash, expected an Array of JSONAPISpec::ArticleResponse")
  end
end
