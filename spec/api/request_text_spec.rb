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
end
