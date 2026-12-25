# frozen_string_literal: true

# A server passes the path and the header values as bytes (binary Strings). What an application
# reads from them is UTF-8 text.
module RequestTextSpec
  include Adornment::API::Parameters

  KEY = Adornment::API::Security::APIKeyHeader.new(name: "X-Key")
  BEARER = Adornment::API::Security::HTTPBearer.new

  class Seen
    include Adornment::Model[]

    Field List[String]
    attr_reader :values

    Field List[String]
    attr_reader :encodings
  end

  class TextEndpoint
    include Adornment::API::Endpoint

    def self.seen(*values) = { values: values, encodings: values.map { |value| value.encoding.name } }

    Get "/raw/{value}"
    Output Seen
    Params value: Path[String]
    def raw(value:) = self.class.seen(value)

    Get "/caf\u00E9"
    Output Seen
    def static = self.class.seen("static")

    Get "/caf\u00E9/{id}/\u65E5\u672C"
    Output Seen
    Params id: Path[String]
    def nested(id:) = self.class.seen(id)

    Get "/headers"
    Output Seen
    Params name: Header[String, alias: "X-Name"], tags: Header[List[String], alias: "X-Tags", default: []]
    def headers(name:, tags:) = self.class.seen(name, *tags)

    Get "/schemes"
    Output Seen
    Params key: Security[KEY], token: Security[BEARER]
    def schemes(key:, token:) = self.class.seen(key, token.credentials)
  end

  class NulEndpoint
    include Adornment::API::Endpoint

    Get "/path/{value}"
    Output Seen
    Params value: Path[String]
    def path(value:) = { values: [value], encodings: [] }

    Get "/keyed"
    Output Seen
    Params q: Query[String, default: "-"], tags: Query[List[String], default: []], trace: Header[String, default: "-"],
           accept: Header[List[String], alias: "X-Accept", default: []], session: Cookie[String, default: "-"]
    def keyed(q:, tags:, trace:, accept:, session:) = { values: [q, *tags, trace, *accept, session], encodings: [] }

    Post "/form"
    Output Seen
    Params name: Form[String], file: Upload[UploadFile, default: nil]
    def form(name:, file:) = { values: [name, file&.filename.to_s], encodings: [] }

    Post "/json"
    Output Seen
    Params note: Body[String, embed: true]
    def json(note:) = { values: [note], encodings: [] }
  end

  class Anything
    include Adornment::Model[]

    Field Any
    attr_reader :value
  end

  class Holder
    include Adornment::Model[]

    Field List[Anything], default: []
    attr_reader :items

    Field AnyOf[Anything, Integer], default: 0
    attr_reader :one

    Field Optional[Holder], default: nil
    attr_reader :inner

    Field Float, default: 0.0
    attr_reader :size
  end

  class Filter
    include Adornment::Model[]

    Field Any, default: nil
    attr_reader :like
  end

  class Resource
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "notes"]

    Field String, default: "1"
    attr_reader :id

    Field Any
    attr_reader :value
  end

  # Each action answers with what it was given.
  class AnyEndpoint
    include Adornment::API::Endpoint

    Post "/body"
    Output Anything
    Params value: Body[Any]
    def body(value:) = { value: value }

    Post "/embedded"
    Output Anything
    Params first: Body[Any], second: Body[List[Any]]
    def embedded(first:, second:) = { value: [first, second] }

    Post "/model"
    Output Anything
    Params holder: Body[Holder]
    def model(holder:) = { value: holder.items.map(&:value) }

    Post "/document"
    Output Anything
    Params note: Body[Adornment::API::JSONAPI[Resource]]
    def document(note:) = { value: note.value }

    Post "/form"
    Output Anything
    Params value: Form[Any]
    def form(value:) = { value: value }

    Post "/parts"
    Output Anything
    Params value: Form[Any, default: nil], items: Form[List[Any], default: []], file: Upload[UploadFile, default: nil]
    def parts(value:, items:, file:) = { value: [value, items, file&.filename] }

    Post "/form-model"
    Output Anything
    Params filter: Form[Filter]
    def form_model(filter:) = { value: filter.like }

    Get "/text/{id}"
    Output Anything
    Params id: Path[Any], q: Query[Any, default: nil], trace: Header[Any, default: nil], session: Cookie[Any, default: nil]
    def text(id:, q:, trace:, session:) = { value: [id, q, trace, session] }

    Get "/filter"
    Output Anything
    Params filter: Query[Filter]
    def filter(filter:) = { value: filter.like }
  end
end

RSpec.describe "request text" do
  let(:app) { Class.new(Adornment::API::App[strict: true]) { mount RequestTextSpec::TextEndpoint }.new }

  # The env as a server builds it: the path and the header values are binary Strings.
  def get(path, headers = {})
    env = Rack::MockRequest.env_for("/")
    env["PATH_INFO"] = path.b
    headers.each { |name, value| env[name] = value.b }
    status, _headers, body = app.call(env)
    [status, JSON.parse(body.each.to_a.join)]
  end

  def seen(*values) = [200, { "values" => values, "encodings" => values.map { "UTF-8" } }]

  def refused(*loc)
    [422, { "detail" => [{ "loc" => loc, "msg" => "Input should be a valid string, unable to parse raw data as a unicode string",
                           "type" => "string_unicode" }] }]
  end

  it "reads a path value as UTF-8 text, sent as bytes or percent-encoded, and an ASCII one too" do
    expect(get("/raw/plain")).to eq(seen("plain"))
    expect(get("/raw/caf\u00E9")).to eq(seen("caf\u00E9"))
    expect(get("/raw/caf%C3%A9")).to eq(seen("caf\u00E9"))
    expect(get("/raw/%E6%97%A5%E6%9C%AC")).to eq(seen("\u65E5\u672C"))
  end

  it "matches a route whose template has letters outside ASCII" do
    expect(get("/caf\u00E9")).to eq(seen("static"))
    expect(get("/caf%C3%A9")).to eq(seen("static"))
    expect(get("/caf\u00E9/\u00FC/\u65E5\u672C")).to eq(seen("\u00FC"))
    expect(get("/caf%C3%A9/7/%E6%97%A5%E6%9C%AC")).to eq(seen("7"))
    expect(get("/cafe").first).to eq(404)
  end

  it "reads a header value as UTF-8 text, and each item of a list" do
    expect(get("/headers", "HTTP_X_NAME" => "plain")).to eq(seen("plain"))
    expect(get("/headers", "HTTP_X_NAME" => "caf\u00E9", "HTTP_X_TAGS" => "\u00FC, b")).to eq(seen("caf\u00E9", "\u00FC", "b"))
  end

  it "decodes a query as Rack does, with the same errors" do
    parser = Rack::Utils.default_query_parser
    read = lambda do |text, unescape|
      parser.parse_query(text.dup, "&", &unescape).to_a.flatten.map { |part| [part, part&.encoding] }
    rescue StandardError => e
      [e.class, e.message]
    end
    random = Random.new(1)
    parts = ["a", "=", "&", "+", "%20", "%C3%A9", "%C3", "%FF", "%", "%4", "%zz", "%2B", "\u00E9", "\xFF", " ", "%00", ";"]
    texts = ["", "plain", "a=1&a=2&b"] + Array.new(3000) { Array.new(random.rand(1..8)) { parts.sample(random: random) }.join }
    differ = texts.flat_map { |text| [text, text.b] }.reject { |text| read.call(text, nil) == read.call(text, Adornment::API::Runtime::Scan::UNESCAPE) }
    expect(differ).to eq([])
  end

  it "hands a security scheme its credential as UTF-8 text" do
    expect(get("/schemes", "HTTP_X_KEY" => "cl\u00E9", "HTTP_AUTHORIZATION" => "Bearer j\u00E9ton")).to eq(seen("cl\u00E9", "j\u00E9ton"))
  end

  it "still refuses bytes that are not UTF-8" do
    expect(get("/raw/%FF")).to eq(refused("path", "value"))
    expect(get("/raw/\xFF")).to eq(refused("path", "value"))
    expect(get("/headers", "HTTP_X_NAME" => "\xFF")).to eq(refused("header", "X-Name"))
    expect(get("/caf%FF").first).to eq(404)
  end

  it "refuses a header list that is not UTF-8 as one item (it cannot be split), and a credential as a missing one" do
    expect(get("/headers", "HTTP_X_NAME" => "a", "HTTP_X_TAGS" => "a, \xFF")).to eq(refused("header", "X-Tags", 0))
    ["Bearer \xFF", "\xFF", "Digest \xFF", "\xFF token"].each do |authorization|
      expect(get("/schemes", "HTTP_X_KEY" => "k", "HTTP_AUTHORIZATION" => authorization)).to eq([401, { "detail" => "Not authenticated" }])
    end
    expect(get("/schemes", "HTTP_X_KEY" => "\xFF", "HTTP_AUTHORIZATION" => "Bearer t")).to eq([401, { "detail" => "Not authenticated" }])
  end

  it "answers a multipart part Rack's parser cannot read (one without a name) with a 422" do
    form = Class.new(Adornment::API::App[]) { mount RequestTextSpec::NulEndpoint }.new
    body = "--X\r\ncontent-disposition: form-data\r\n\r\nx\r\n--X--\r\n"
    response = Rack::MockRequest.new(form).post("/form", input: body, "CONTENT_TYPE" => "multipart/form-data; boundary=X")
    # Rack 3's parser breaks on the part (NoMethodError); Rack 2's leaves it out, so the form has no fields.
    detail = if Rack.release < "3" then { "loc" => %w[body name], "msg" => "Field required", "type" => "missing" }
             else { "loc" => ["body"], "msg" => "Malformed multipart body: a part could not be read", "type" => "form_invalid" }
             end
    expect([response.status, JSON.parse(response.body), response.errors]).to eq([422, { "detail" => [detail] }, ""])
  end

  describe "a NUL byte" do
    nul_app = Class.new(Adornment::API::App[]) { mount RequestTextSpec::NulEndpoint }.new

    def answer(app, method, path, env = {})
      response = Rack::MockRequest.new(app).request(method, path, env)
      body = JSON.parse(response.body)
      [response.status, response.status == 200 ? body["values"] : body["detail"].map { |d| [d["type"], d["loc"], d["msg"], d.key?("input")] }]
    end

    def multipart(name, filename)
      body = "--X\r\ncontent-disposition: form-data; name=\"name\"\r\n\r\n#{name}\r\n" \
             "--X\r\ncontent-disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\ncontent-type: text/plain\r\n\r\nhi\r\n--X--\r\n"
      { :input => body, "CONTENT_TYPE" => "multipart/form-data; boundary=X" }
    end

    it "is refused in the path, the query, a header, a cookie and a form: 422, and the text is not repeated" do
      nul = [422, [["null_byte", %w[path value], "Input should not hold a NUL byte", false]]]
      expect(answer(nul_app, "GET", "/path/a%00b")).to eq(nul)
      expect(answer(nul_app, "GET", "/path/%00")).to eq(nul)
      query = [422, [["query_invalid", ["query"], "Malformed query string: it holds a NUL byte", false]]]
      expect(answer(nul_app, "GET", "/keyed", "QUERY_STRING" => "q=a%00b")).to eq(query)
      expect(answer(nul_app, "GET", "/keyed", "QUERY_STRING" => "tags=a&tags=b%00")).to eq(query)
      expect(answer(nul_app, "GET", "/keyed", "QUERY_STRING" => "other%00=1")).to eq(query)
      expect(answer(nul_app, "GET", "/keyed", "QUERY_STRING" => "q=a\0b")).to eq(query)
      expect(answer(nul_app, "GET", "/keyed", "HTTP_TRACE" => "a\0b")).to eq([422, [["null_byte", %w[header trace], "Input should not hold a NUL byte", false]]])
      expect(answer(nul_app, "GET", "/keyed", "HTTP_X_ACCEPT" => "a, b\0"))
        .to eq([422, [["null_byte", %w[header X-Accept], "Input should not hold a NUL byte", false]]])
      expect(answer(nul_app, "GET", "/keyed", "HTTP_COOKIE" => "session=a%00b"))
        .to eq([422, [["cookie_invalid", ["cookie"], "Malformed Cookie header: it holds a NUL byte", false]]])
      expect(answer(nul_app, "POST", "/form", :input => "name=a%00b", "CONTENT_TYPE" => "application/x-www-form-urlencoded"))
        .to eq([422, [["form_invalid", ["body"], "Malformed form body: it holds a NUL byte", false]]])
      expect(answer(nul_app, "POST", "/form", multipart("a\0b", "a.txt")))
        .to eq([422, [["form_invalid", ["body"], 'Malformed multipart body: field "name" holds a NUL byte', false]]])
      expect(answer(nul_app, "POST", "/form", multipart("a", "a%00.txt")))
        .to eq([422, [["form_invalid", ["body"], 'Malformed multipart body: field "file" holds a NUL byte', false]]])
    end

    it "leaves text without one alone, and JSON text, which says what it holds" do
      expect(answer(nul_app, "GET", "/path/a%2500b")).to eq([200, ["a%00b"]]) # the three characters %, 0, 0
      expect(answer(nul_app, "GET", "/keyed", "QUERY_STRING" => "q=a%2500&tags=0&tags=00", "HTTP_TRACE" => "t", "HTTP_X_ACCEPT" => "a, b",
                                              "HTTP_COOKIE" => "session=s"))
        .to eq([200, ["a%00", "0", "00", "t", "a", "b", "s"]])
      expect(answer(nul_app, "POST", "/form", multipart("a", "a.txt"))).to eq([200, ["a", "a.txt"]])
      expect(answer(nul_app, "POST", "/json", :input => '{"note":"a\u0000b"}', "CONTENT_TYPE" => "application/json")).to eq([200, ["a\0b"]])
    end
  end

  describe "what no response could say back, in an Any" do
    let(:any) { Rack::MockRequest.new(build(RequestTextSpec::AnyEndpoint)) }
    let(:finite) { "Input should be a finite number" }
    let(:unicode) { "Input should be a valid string, unable to parse raw data as a unicode string" }

    def errors(response)
      expect(response.status).to eq(422)
      JSON.parse(response.body).fetch("detail").map { |detail| [detail["loc"], detail["type"], detail["msg"]] }
    end

    def json(path, body, type = "application/json") = any.post(path, "CONTENT_TYPE" => type, input: body)

    it "is refused in a JSON body, wherever the Any is, as a typed value would be" do
      expect(errors(json("/body", "1e400"))).to eq([[["body"], "finite_number", finite]])
      expect(errors(json("/body", '{"a":[1,-1e400,1e400]}'))).to eq([[["body", "a", 1], "finite_number", finite]])
      expect(errors(json("/body", %({"a":{"b":"\xFF"}}).b))).to eq([[%w[body a b], "string_unicode", unicode]])
      expect(errors(json("/body", %({"\xFF":1}).b))).to eq([[["body", "\uFFFD"], "string_unicode", unicode]])
      expect(errors(json("/embedded", '{"first":1e400,"second":[{},[1e400]]}')))
        .to eq([[%w[body first], "finite_number", finite], [["body", "second", 1, 0], "finite_number", finite]])
      expect(errors(json("/model", '{"items":[{"value":1},{"value":1e400}]}'))).to eq([[["body", "items", 1, "value"], "finite_number", finite]])
      expect(errors(json("/model", '{"one":{"value":1e400}}'))).to eq([[%w[body one value], "finite_number", finite]])
      expect(errors(json("/document", '{"data":{"type":"notes","attributes":{"value":1e400}}}')))
        .to eq([[%w[body data attributes value], "finite_number", finite]])
    end

    it "is refused in a form, a path, a query, a header and a cookie" do
      expect(errors(any.post("/form", "CONTENT_TYPE" => "application/x-www-form-urlencoded", input: "value=%FF"))).to eq([[%w[body value], "string_unicode", unicode]])
      expect(errors(any.get("/text/%FF"))).to eq([[%w[path id], "string_unicode", unicode]])
      expect(errors(any.get("/text/1?q=a&q=%FF"))).to eq([[%w[query q], "string_unicode", unicode]])
      expect(errors(any.get("/text/1", "HTTP_TRACE" => "\xFF".b))).to eq([[%w[header trace], "string_unicode", unicode]])
      expect(errors(any.get("/text/1", "HTTP_COOKIE" => "session=%FF"))).to eq([[%w[cookie session], "string_unicode", unicode]])
      expect(errors(any.get("/filter?like[a]=%FF"))).to eq([[%w[query like a], "string_unicode", unicode]])
    end

    it "is a file sent as a form field, refused as by a String field: files are an Upload" do
      file = ["a.txt", "hello"]
      text = "Input should be a valid string"
      expect(errors(any.post("/form", multipart([["value", file]])))).to eq([[%w[body value], "string_type", text]])
      expect(errors(any.post("/parts", multipart([["value", file], %w[items a], ["items", file]]))))
        .to eq([[%w[body value], "string_type", text], [["body", "items", 1], "string_type", text]])
      expect(errors(any.post("/form-model", multipart([["like", file]])))).to eq([[%w[body like], "string_type", text]])
      expect(JSON.parse(any.post("/parts", multipart([%w[value a], %w[items b], ["file", file]])).body)).to eq("value" => ["a", ["b"], "a.txt"])
      expect(JSON.parse(json("/body", '{"tempfile":1}').body)).to eq("value" => { "tempfile" => 1 }) # a name like any other
    end

    it "leaves the errors of the types as they are, and every other value" do
      expect(errors(json("/model", '{"items":[{"value":1e400}],"size":1e400}'))).to eq([[%w[body size], "finite_number", finite]])
      [1, 1.5, nil, true, "\u00E9", { "a" => [{}, [], "\u0000"] }].each do |value|
        response = json("/body", JSON.generate(value))
        expect([response.status, JSON.parse(response.body)]).to eq([200, { "value" => value }])
      end
    end

    it "does not look at the names a query model ignores" do
      expect(any.get("/filter?like=a&utm=%FF").status).to eq(200)
    end
  end
end
