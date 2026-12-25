# frozen_string_literal: true

require_relative "../../examples/shop/app"

# Requests no honest client sends, to every operation of the fixture apps: text that is not text,
# numbers that are not numbers, bodies that are deep, wide, cut short or of another kind than they
# say. Whatever arrives, the app answers: it does not raise, it logs nothing as unhandled, the
# status is one the document lists for the operation the request reaches (the router's own 404 and
# 405 where it reaches none), and the answer comes within a time that does not grow with what was
# sent. Each is sent twice where the app has credentials to give: without them, and with them, so
# that what stands behind a 401 is reached too.
module HostileRequestsSpec
  BAD_TEXT = "\xFF\xFE".b.freeze
  DIGITS = ("9" * 1_000_000).freeze
  DEEP = 10_000
  WIDE = 50_000
  # Generous: the slowest of these requests, 6 MB of JSON that is echoed, takes under a second on a laptop. Counting
  # coverage makes it two to three times as long.
  BUDGET = ENV["COVERAGE"] == "1" ? 6.0 : 3.0

  # What stands in a path's `{placeholder}`, already escaped.
  SEGMENTS = {
    "plain" => "1",
    "not UTF-8" => "%FF%FE",
    "NUL" => "a%00b",
    "long" => "a" * 10_000,
    "long number" => "9" * 1_000_000,
    "non-ASCII" => "%E2%82%AC",
    "overlong slash" => "%C0%AF",
    "dots" => "..%2F..%2Fetc%2Fpasswd",
    "bad escape" => "%zz",
    "cut escape" => "%E2%82",
    "exponent" => "1e999",
    "negative zero" => "-0",
    "space" => "%20",
    "line break" => "a%0D%0Ab"
  }.freeze

  QUERIES = {
    "bad escape" => "%zz=%zz",
    "cut escape" => "a=%E2%82",
    "two shapes of one name" => "a[]=1&a[b]=2",
    "deep nesting" => "a#{'[b]' * 200}=1",
    "many parameters" => (0...5000).map { |i| "p#{i}=1" }.join("&"),
    "one name many times" => (["ids=1"] * 5000).join("&"),
    "long value" => "q=#{'a' * 100_000}",
    "no names" => "&&&===&=&",
    "not UTF-8 names" => "%FF=1&%FF[%FF]=2",
    "long include" => "include=#{(['a'] * 1000).join('.')}",
    "many includes" => "include=#{(['a'] * 5000).join(',')}",
    "fields of no type" => "fields=1&fields[]=2&fields[][]=3&fields[a][b]=4",
    "many fields" => (0...2000).map { |i| "fields[t#{i}]=a,b,c" }.join("&")
  }.freeze

  # Values for each query parameter, header and cookie an operation declares.
  VALUES = {
    "not UTF-8" => BAD_TEXT,
    "NUL" => "a\0b",
    "long number" => "9" * 1_000_000,
    "infinity" => "Infinity",
    "not a number" => "NaN",
    "exponent" => "1e999",
    "empty" => "",
    "long" => "a" * 100_000
  }.freeze

  AUTHORIZATION = {
    "Basic, not Base64" => "Basic !!!",
    "Basic, not UTF-8" => "Basic #{["#{BAD_TEXT}:#{BAD_TEXT}"].pack('m0')}",
    "Basic, no colon" => "Basic #{['user'].pack('m0')}",
    "Basic, long" => "Basic #{'A' * 100_000}",
    "Bearer, not UTF-8" => "Bearer #{BAD_TEXT}",
    "Bearer, no token" => "Bearer",
    "Bearer, blank token" => "Bearer   ",
    "Bearer, NUL" => "Bearer a\0b",
    "Digest" => "Digest #{BAD_TEXT}",
    "no scheme" => BAD_TEXT,
    "empty" => ""
  }.freeze

  JSON_BODIES = {
    "nothing" => "",
    "blank" => " \n\t ",
    "null" => "null",
    "a number" => "1",
    "a string" => '"x"',
    "an array" => "[]",
    "an empty object" => "{}",
    "true" => "true",
    "not a number" => "NaN",
    "not a number inside" => '{"data":[NaN],"n":NaN}',
    "infinity" => "Infinity",
    "minus infinity" => '{"data":-Infinity}',
    "exponent" => '{"data":1e999,"n":-1e999}',
    "long number" => DIGITS,
    "long number inside" => %({"data":{"type":"x","id":#{DIGITS}}}),
    "long number in a string" => %({"data":{"type":"x","id":"#{DIGITS}"}}),
    "cut short" => '{"data":{"type":',
    "deep, cut short" => "[" * DEEP,
    "deep arrays" => ("[" * DEEP) + ("]" * DEEP),
    "deep objects" => "#{'{"data":' * DEEP}1#{'}' * DEEP}",
    "wide object" => "{#{(0...WIDE).map { |i| %("k#{i}":#{i}) }.join(',')}}",
    "wide array" => "[#{(['{}'] * WIDE).join(',')}]",
    "not UTF-8" => %({"data":"#{BAD_TEXT}"}).b,
    "not UTF-8 key" => %({"#{BAD_TEXT}":1}).b,
    "UTF-16" => '{"data":1}'.encode("UTF-16LE").b,
    "byte order mark" => "\xEF\xBB\xBF{}".b,
    "NUL in a string" => '{"data":"a\u0000b","name":"a\u0000b","title":"\u0000"}',
    "lone surrogate" => '{"data":"\ud800","name":"\udfff"}',
    "one key twice" => '{"data":1,"data":{"type":"x"},"data":[]}',
    "a comment" => "/* */ {}",
    "trailing text" => "{} {}",
    "JavaScript" => '{"__proto__":{"admin":true},"constructor":{"prototype":{"admin":true}}}'
  }.freeze

  # JSON:API documents: resources of no type, linkage in circles, and more of everything.
  def self.json_api_bodies = (@json_api_bodies ||= build_json_api_bodies.freeze)

  def self.build_json_api_bodies
    linked = -> (type, id) { { type: type, id: id } }
    circle = (0...WIDE).map do |i|
      { type: "variants", id: i.to_s, attributes: { color: "red" }, relationships: { next: { data: linked.call("variants", ((i + 1) % WIDE).to_s) } } }
    end
    {
      "data of every kind" => { data: [1, "a", nil, [], {}, { type: 1, id: {} }] },
      "type and id of other kinds" => { data: { type: ["x"], id: { a: 1 }, attributes: [], relationships: "x" } },
      "included of another kind" => { data: { type: "x", id: "1" }, included: { type: "x" } },
      "included of every kind" => { data: { type: "x", id: "1" }, included: [1, "a", nil, [], {}, { type: nil, id: nil }] },
      "many included, in a circle" => { data: { type: "x", id: "1", relationships: { next: { data: linked.call("variants", "0") } } }, included: circle },
      "one included many times" => { data: { type: "x", id: "1" }, included: [{ type: "variants", id: "1", attributes: { color: "red" } }] * WIDE },
      "many relationships" => { data: { type: "x", id: "1", relationships: (0...WIDE).to_h { |i| ["r#{i}", { data: linked.call("x", i.to_s) }] } } },
      "long linkage" => { data: { type: "x", id: "1", relationships: { variants: { data: (0...WIDE).map { |i| linked.call("variants", i.to_s) } } } } },
      "linkage of every kind" => { data: { type: "x", id: "1", relationships: { variants: { data: [1, nil, [], { type: [], id: {} }] }, a: 1, b: { data: 1 } } } },
      "deep attributes" => { data: { type: "x", id: "1", attributes: (0...90).reduce(1) { |inner, _| { a: inner } } } }
    }.transform_values { |document| JSON.generate(document) }
  end

  FORMS = {
    "bad escape" => "%zz=%zz&a=%E2%82",
    "two shapes of one name" => "a[]=1&a[b]=2",
    "deep nesting" => "a#{'[b]' * 200}=1",
    "many fields" => (0...5000).map { |i| "p#{i}=1" }.join("&"),
    "not UTF-8" => "username=%FF%FE&password=%FF&note=%FF&reason=%FF",
    "NUL" => "username=a%00b&password=%00&note=%00&reason=%00",
    "JSON" => '{"username":"a"}',
    "nothing" => ""
  }.freeze

  CONTENT_TYPES = {
    "none" => nil,
    "text" => "text/plain",
    "not a media type" => "////",
    "not UTF-8" => "application/json; charset=#{BAD_TEXT}".b,
    "UTF-16 JSON" => "application/json; charset=utf-16",
    "multipart without a boundary" => "multipart/form-data",
    "long" => "application/#{'a' * 100_000}",
    "parameters only" => ";;;=;",
    "JSON:API with an extension" => 'application/vnd.api+json; ext="https://example.com/ext"; profile=x'
  }.freeze

  ACCEPTS = {
    "not UTF-8" => BAD_TEXT,
    "bad quality" => "*/*;q=abc, application/json;q=-1, text/html;q=",
    "many" => (["application/json;q=0.#{rand(9)}"] * 5000).join(","),
    "nothing JSON" => "image/png",
    "JSON:API with parameters" => "application/vnd.api+json; ext=x, application/vnd.api+json; profile=y",
    "empty" => ""
  }.freeze

  METHODS = %w[GET HEAD POST PUT PATCH DELETE OPTIONS TRACE CONNECT PROPFIND get].freeze
  ROUTER = [404, 405].freeze
  # What content negotiation answers a JSON:API operation. A document that lists no 406 anywhere
  # was generated before negotiation was documented; these two are then taken as listed.
  NEGOTIATION = [406, 415].freeze

  # Whole paths, whatever the app routes.
  PATHS = {
    "two slashes" => "//",
    "dots" => "/../../etc/passwd",
    "encoded dots" => "/%2e%2e/%2e%2e/",
    "not UTF-8" => "/%FF%FE",
    "NUL" => "/items/%00",
    "long" => "/#{'a/' * 50_000}",
    "one long segment" => "/#{'a' * 100_000}",
    "bad escape" => "/%zz/%",
    "a URL" => "/http://example.com/",
    "backslashes" => "/items\\..\\admin"
  }.freeze

  Sent = Data.define(:what, :verb, :path, :env, :routed)

  # The requests for one operation of a document: `routed` says the request keeps the operation's
  # verb and a path its route matches, so the answer is the operation's. Any other may reach no
  # route, or another one (`PATCH /items/export.csv` is `PATCH /items/{id}`).
  class Requests
    def initialize(document, verb, path, operation)
      @document = document
      @verb = verb.upcase
      @template = path
      @operation = operation
      @parameters = operation.fetch("parameters", [])
    end

    def each(&)
      path = @template.gsub(/\{[^}]*\}/, "1")
      SEGMENTS.each { |name, value| send_to("path: #{name}", @template.gsub(/\{[^}]*\}/, value), {}, routed: false, &) } if @template.include?("{")
      QUERIES.each { |name, query| send_to("query: #{name}", path, { "QUERY_STRING" => query }, &) }
      declared(path, &)
      AUTHORIZATION.each { |name, value| send_to("Authorization: #{name}", path, { "HTTP_AUTHORIZATION" => value }, &) }
      ACCEPTS.each { |name, value| send_to("Accept: #{name}", path, { "HTTP_ACCEPT" => value }, &) }
      send_to("Cookie: not UTF-8", path, { "HTTP_COOKIE" => "a=#{BAD_TEXT}; #{BAD_TEXT}=b; session_id=%FF; currency=%00" }, &)
      send_to("Cookie: long", path, { "HTTP_COOKIE" => (0...3000).map { |i| "c#{i}=#{'v' * 30}" }.join("; ") }, &)
      bodies(path, &)
      (METHODS - [@verb]).each { |verb| yield Sent.new("method: #{verb}", verb, path, {}, false) }
    end

    private

    def send_to(what, path, env, routed: true)
      yield Sent.new(what, @verb, path, env, routed)
    end

    # Every declared query parameter, header and cookie, one bad value each, then all at once.
    def declared(path, &)
      VALUES.each do |name, value|
        all = {}
        @parameters.each do |parameter|
          env = parameter_env(parameter, value) or next
          send_to("#{parameter['in']} #{parameter['name']}: #{name}", path, env, &)
          all.merge!(env) { |_key, old, new| "#{old}&#{new}" }
        end
        send_to("every parameter: #{name}", path, all, &) if all.size > 1
      end
    end

    def parameter_env(parameter, value)
      name = parameter["name"]
      case parameter["in"]
      when "query" then { "QUERY_STRING" => "#{escape(name)}=#{escape(value)}" }
      when "header" then { "HTTP_#{name.upcase.tr('-', '_')}" => value }
      when "cookie" then { "HTTP_COOKIE" => "#{name}=#{value}" }
      end
    end

    def escape(text) = text.b.gsub(/[^A-Za-z0-9_.\[\]-]/n) { |byte| format("%%%02X", byte.ord) }

    def bodies(path, &)
      content = @operation.dig("requestBody", "content") || {}
      type = content.keys.first
      json = content.keys.grep(/json/).first || "application/json"
      JSON_BODIES.each { |name, body| send_to("JSON: #{name}", path, { input: body, "CONTENT_TYPE" => json }, &) }
      HostileRequestsSpec.json_api_bodies.each { |name, body| send_to("JSON:API: #{name}", path, { input: body, "CONTENT_TYPE" => json }, &) }
      FORMS.each { |name, body| send_to("form: #{name}", path, { input: body, "CONTENT_TYPE" => "application/x-www-form-urlencoded" }, &) }
      Multipart.new(fields(content)).each { |name, env| send_to("multipart: #{name}", path, env, &) }
      CONTENT_TYPES.each do |name, value|
        env = { input: type ? '{"data":{"type":"x","id":"1"}}' : "x" }
        env["CONTENT_TYPE"] = value if value
        send_to("Content-Type: #{name}", path, env, &)
      end
    end

    # The fields of the operation's form: name => whether it is a file (or a list of them).
    def fields(content)
      schema = content.each_value.filter_map { |media| media["schema"] }.map { |each| resolve(each) }.find { |each| each["properties"] }
      return { "file" => true, "note" => false } unless schema

      schema["properties"].to_h { |name, property| [name, JSON.generate(property).include?("contentMediaType")] }
    end

    def resolve(schema) = schema.key?("$ref") ? @document.dig(*schema["$ref"].delete_prefix("#/").split("/")) : schema
  end

  # multipart/form-data bodies: parts where the other kind belongs, and parts that are not parts.
  class Multipart
    BOUNDARY = "HostileBoundary"

    def initialize(fields)
      @fields = fields
    end

    def each
      files = @fields.select { |_name, file| file }.keys
      texts = @fields.reject { |_name, file| file }.keys
      yield "files in text fields", body(@fields.keys.map { |name| file(name, "a.txt", "x") })
      yield "text in file fields", body(@fields.keys.map { |name| text(name, "x") })
      yield "every field twice", body(@fields.keys.flat_map { |name| [file(name, "a", "x"), text(name, "x"), text("#{name}[]", "y"), text("#{name}[a]", "z")] })
      yield "file names", body(files.flat_map { |name| ["a\0b", BAD_TEXT, "../../etc/passwd", "a" * 10_000, ""].map { |filename| file(name, filename, "x") } } +
                               texts.map { |name| text(name, "x") })
      yield "not UTF-8 text", body(files.map { |name| file(name, "a", BAD_TEXT) } + texts.map { |name| text(name, BAD_TEXT) })
      yield "NUL in text", body(files.map { |name| file(name, "a", "\0") } + texts.map { |name| text(name, "a\0b") })
      yield "not UTF-8 field names", body([text(BAD_TEXT, "x"), file("#{BAD_TEXT}[]", "a", "x")])
      yield "a part without a name", body(["content-disposition: form-data\r\n\r\nx\r\n"])
      yield "a part without headers", body(["\r\nx\r\n"])
      yield "many parts", body((0...5000).map { |i| text("p#{i}", "x") })
      yield "many files", body((0...200).map { |i| file("f#{i}", "a", "x") })
      yield "a long part header", body(["content-disposition: form-data; name=\"a\"; #{'x' * 100_000}\r\n\r\nx\r\n"])
      yield "cut short", { input: "--#{BOUNDARY}\r\ncontent-disposition: form-data; name=\"a\"\r\n\r\nx", "CONTENT_TYPE" => type }
      yield "no parts", { input: "--#{BOUNDARY}--\r\n", "CONTENT_TYPE" => type }
      yield "nothing", { input: "", "CONTENT_TYPE" => type }
      yield "another boundary", { input: "--other\r\ncontent-disposition: form-data; name=\"a\"\r\n\r\nx\r\n--other--\r\n", "CONTENT_TYPE" => type }
      yield "no boundary", { input: "x", "CONTENT_TYPE" => "multipart/form-data" }
      yield "a long boundary", { input: "x", "CONTENT_TYPE" => "multipart/form-data; boundary=#{'b' * 100_000}" }
      yield "multipart/mixed", { input: body([text("a", "x")])[:input], "CONTENT_TYPE" => "multipart/mixed; boundary=#{BOUNDARY}" }
    end

    private

    def type = "multipart/form-data; boundary=#{BOUNDARY}"
    def text(name, value) = "content-disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n".b
    def file(name, filename, content) = "content-disposition: form-data; name=\"#{name}\"; filename=\"#{filename}\"\r\ncontent-type: text/plain\r\n\r\n#{content}\r\n".b
    def body(parts) = { input: "#{parts.map { |part| "--#{BOUNDARY}\r\n#{part}" }.join}--#{BOUNDARY}--\r\n".b, "CONTENT_TYPE" => type }
  end

  # Takes everything and answers with it, so that nothing is refused by a type.
  class EchoEndpoint
    include Adornment::API::Endpoint

    class Echo
      include Adornment::Model[]

      Field Any
      attr_reader :value
    end

    Post "/json/{id}"
    Output Echo
    Params id: Path[Any], value: Body[Any], q: Query[Any, default: nil], x_trace: Header[Any, default: nil], session: Cookie[Any, default: nil]
    def json(id:, value:, q:, x_trace:, session:) = { value: [id, value, q, x_trace, session] }

    Post "/form"
    Output Echo
    Params value: Form[Any], note: Form[Any, default: nil]
    def form(value:, note:) = { value: [value, note] }
  end

  RSpec.describe "hostile requests" do
    before do
      { "ParametersFixture" => "parameters_endpoint.rb", "OperationsFixture" => "operations_endpoint.rb", "ErrorsFixture" => "errors_endpoint.rb",
        "SecurityFixture" => "security/endpoint.rb" }.each { |name, file| load fixture(file) unless Object.const_defined?(name) }
    end

    # Sends `sent`; what is wrong with the answer, or nil. `placeholders`: the app's actions return
    # nothing real, so a request that passes ends in the 500 of a response that does not match its
    # schema; that 500 is the fixture's, any other is the request's.
    def problem(stack, sent, allowed, placeholders, credentials)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      env = { "PATH_INFO" => sent.path, "REQUEST_METHOD" => sent.verb }.merge(credentials, sent.env)
      response = Rack::MockRequest.new(stack).request("GET", "/", env)
      took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      return nil if placeholders && response.status == 500 && response.errors.include?("ResponseValidationError")

      if !allowed.include?(response.status) then "answered #{response.status}, not one of #{allowed.join(', ')}: #{response.body[0, 200]}"
      elsif response.status >= 500 then "answered #{response.status}: #{response.body[0, 200]}"
      elsif !response.errors.empty? then "logged #{response.errors[0, 300]}"
      elsif took > BUDGET then "took #{took.round(2)} s"
      end
    rescue StandardError, SystemStackError, NoMemoryError => e
      "raised #{e.class}: #{e.message[0, 200]}"
    end

    # verb => the statuses the document lists for it on this path. HEAD is answered as GET is.
    def listed(document, item)
      undocumented = document["paths"].each_value.any? { |each| each.each_value.any? { |operation| operation["responses"].key?("406") } } ? [] : NEGOTIATION
      statuses = item.to_h { |verb, operation| [verb.upcase, operation["responses"].keys.map(&:to_i) | undocumented] }
      statuses["HEAD"] ||= statuses["GET"] if statuses.key?("GET")
      statuses
    end

    # @return [Array(Array<String>, Integer)] what went wrong, and how many requests were sent
    def problems(app, stack: app, placeholders: false, credentials: {})
      document = app.openapi
      found = []
      count = 0
      # A request that may reach another route gets what that route lists: any refusal of the document.
      refusals = document["paths"].each_value.flat_map { |item| listed(document, item).values.flatten }.uniq.grep(400..499)
      document["paths"].each do |path, item|
        statuses = listed(document, item)
        item.each do |verb, operation|
          Requests.new(document, verb, path, operation).each do |sent|
            count += 1
            allowed = statuses.fetch(sent.verb, [])
            wrong = problem(stack, sent, sent.routed ? allowed : allowed | refusals | ROUTER, placeholders, credentials) or next
            found << "#{verb.upcase} #{path} (#{sent.what}): #{wrong}"
          end
        end
      end
      PATHS.each do |name, path|
        METHODS.first(6).each do |verb|
          count += 1
          wrong = problem(stack, Sent.new(name, verb, path, {}, false), refusals | ROUTER, placeholders, credentials) or next
          found << "#{verb} #{name}: #{wrong}"
        end
      end
      [found, count]
    end

    describe "the shop" do
      let(:app) { Shop.app(strict: false) }
      let(:stack) { with_session(app) }

      # The requests change what the shop holds (as its admin they may delete all of it).
      around do |example|
        Shop::Store.instance.reset!
        example.run
        Shop::Store.instance.reset!
      end

      it "answers every one of them as its document says, and in time" do
        found, count = problems(app, stack: stack)
        expect(found.first(20)).to eq([])
        expect(count).to be > 4000
      end

      it "answers them the same way to its admin, whose requests are read past the 401" do
        signed_in = Rack::MockRequest.new(stack).post("/auth/token", params: { username: "ann@example.com", password: "secret" })
        token = JSON.parse(signed_in.body).fetch("access_token")
        found, = problems(app, stack: stack, credentials: { "HTTP_AUTHORIZATION" => "Bearer #{token}" })
        expect(found.first(20)).to eq([])
      end
    end

    it "the errors app answers every one of them as its document says, and in time" do
      found, count = problems(ErrorsFixture::App.new)
      expect(found.first(20)).to eq([])
      expect(count).to be > 300
    end

    it "an app that answers with whatever it was sent answers every one of them as its document says, and in time" do
      found, count = problems(build(EchoEndpoint))
      expect(found.first(20)).to eq([])
      expect(count).to be > 300
    end

    # A token of this fixture is "good-" and the scopes it grants.
    { "without credentials" => {}, "with credentials" => { "HTTP_AUTHORIZATION" => "Bearer good-me-items-status-read-admin", "HTTP_X_KEY" => "k" } }
      .each do |name, credentials|
      it "the security app answers every one of them as its document says, and in time (#{name})" do
        found, count = problems(SecurityFixture::App.new, credentials: credentials)
        expect(found.first(20)).to eq([])
        expect(count).to be > 2000
      end
    end

    # These two fixtures are written for their documents: their actions return placeholders.
    { "the parameters app" => -> { ParametersFixture::App.new }, "the operations app" => -> { OperationsFixture::App.new } }.each do |name, app|
      it "#{name} answers every one of them with no error but its placeholder's" do
        found, count = problems(app.call, placeholders: true)
        expect(found.first(20)).to eq([])
        expect(count).to be > 900
      end
    end
  end
end
