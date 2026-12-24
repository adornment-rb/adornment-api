# frozen_string_literal: true

require "json_schemer"
require "uri"
require_relative "../../examples/shop/app"

# A document is a promise about what the app answers. Here the fixture apps are asked, operation by
# operation, the way their documents say to ask (and in a few ways they say not to), and every
# answer is held against the document: its status is listed for the operation, its media type is
# listed for the status, its body matches the schema written there, and it has the headers the
# document requires. The documents themselves are checked as OpenAPI 3.1.
module ResponseContractSpec
  JSON_TYPE = %r{\Aapplication/(?:[\w.-]+\+)?json\z}

  # What a client that reads `document` would send: a value for a schema, from what the schema says.
  class Examples
    FORMATS = { "date" => "2026-01-02", "date-time" => "2026-01-02T03:04:05Z", "email" => "new@example.com", "uri" => "https://example.com/a",
                "uuid" => "123e4567-e89b-42d3-a456-426614174000", "time" => "03:04:05" }.freeze

    def initialize(document)
      @document = document
    end

    def resolve(schema) = schema.key?("$ref") ? @document.dig(*schema["$ref"].delete_prefix("#/").split("/")) : schema

    def value(schema, depth = 0)
      schema = resolve(schema)
      return schema["const"] if schema.key?("const")
      return schema["enum"].first if schema["enum"]
      return schema["examples"].first if schema["examples"].is_a?(Array) && !schema["examples"].empty?

      choices = schema["anyOf"] || schema["oneOf"]
      return value(choices.find { |choice| resolve(choice)["type"] != "null" } || choices.first, depth) if choices

      typed(schema, Array(schema["type"]).find { |type| type != "null" } || (schema["properties"] ? "object" : nil), depth)
    end

    private

    def typed(schema, type, depth)
      case type
      when "object" then schema.fetch("properties", {}).slice(*schema.fetch("required", [])).transform_values { |property| value(property, depth + 1) }
      when "array" then depth > 6 || !schema["items"] ? [] : [value(schema["items"], depth + 1)] * [schema["minItems"].to_i, 1].max
      when "string" then string(schema)
      when "integer" then number(schema).to_i
      when "number" then number(schema).to_f
      when "boolean" then false
      end
    end

    # "1": what stands in the path too, so an id in a body names the resource the path names.
    def string(schema)
      FORMATS[schema["format"]] || ("1" * [schema["minLength"].to_i, 1].max)
    end

    def number(schema)
      low = schema["minimum"] || schema["exclusiveMinimum"]&.+(1) || 1
      high = schema["maximum"] || schema["exclusiveMaximum"]&.-(1) || low
      low.clamp(low, [high, low].max)
    end
  end

  Sent = Data.define(:what, :path, :env)

  # The requests for one operation.
  class Requests
    def initialize(document, template, operation, helpers)
      @examples = Examples.new(document)
      @template = template
      @operation = operation
      @parameters = operation.fetch("parameters", [])
      @helpers = helpers
    end

    def each
      documented = path("1")
      yield Sent.new("as documented", documented, parameters.merge(body))
      yield Sent.new("every parameter", documented, parameters(required: false).merge(body))
      yield Sent.new("nothing", documented, {})
      yield Sent.new("another kind of path value", path("x"), parameters.merge(body)) if @template.include?("{")
      yield Sent.new("a path value nothing has", path("999999"), parameters.merge(body)) if @template.include?("{")
      yield Sent.new("another kind of body", documented, parameters.merge(input: '{"data":[1],"items":1,"name":7}', "CONTENT_TYPE" => media_type || "application/json"))
      yield Sent.new("a body that is not JSON", documented, parameters.merge(input: "{", "CONTENT_TYPE" => media_type || "application/json"))
      yield Sent.new("another media type", documented, parameters.merge(input: "x", "CONTENT_TYPE" => "text/plain"))
      yield Sent.new("no answer the client accepts", documented, parameters.merge(body, "HTTP_ACCEPT" => "image/png"))
      with = "application/vnd.api+json; charset=utf-8"
      yield Sent.new("JSON:API with parameters, accepted", documented, parameters.merge(body, "HTTP_ACCEPT" => with))
      yield Sent.new("JSON:API with parameters, sent", documented, parameters.merge(body, "CONTENT_TYPE" => with))
      yield Sent.new("other kinds of parameters", documented, wrong_parameters.merge(body))
    end

    private

    def path(value) = @template.gsub(/\{[^}]*\}/, value)
    def media_type = @operation.dig("requestBody", "content")&.keys&.first

    # Query parameters, headers and cookies as the document describes them.
    def parameters(required: true)
      query = {}
      env = {}
      @parameters.each do |parameter|
        next if parameter["in"] == "path" || (required && !parameter["required"])

        value = @examples.value(parameter["schema"])
        next if value.nil?

        case parameter["in"]
        when "query" then query[parameter["name"]] = value.is_a?(Hash) ? value.to_h { |key, each| ["#{parameter['name']}[#{key}]", each] } : value
        when "header" then env["HTTP_#{parameter['name'].upcase.tr('-', '_')}"] = Array(value).join(", ")
        when "cookie" then env["HTTP_COOKIE"] = [env["HTTP_COOKIE"], "#{parameter['name']}=#{value}"].compact.join("; ")
        end
      end
      flat = query.flat_map { |name, value| value.is_a?(Hash) ? value.to_a : [[name, value]] }
      flat.empty? ? env : env.merge("QUERY_STRING" => URI.encode_www_form(flat))
    end

    def wrong_parameters
      names = @parameters.select { |parameter| parameter["in"] == "query" }.map { |parameter| [parameter["name"], "\u00E9 x"] }
      headers = @parameters.select { |parameter| parameter["in"] == "header" }.to_h { |parameter| ["HTTP_#{parameter['name'].upcase.tr('-', '_')}", ""] }
      names.empty? ? headers : headers.merge("QUERY_STRING" => URI.encode_www_form(names))
    end

    # The request body the document describes, in its media type.
    def body
      type = media_type or return {}
      schema = @operation.dig("requestBody", "content", type, "schema") or return {}
      value = @examples.value(schema)
      case type
      when JSON_TYPE then { input: JSON.generate(value), "CONTENT_TYPE" => type }
      when "application/x-www-form-urlencoded" then { input: URI.encode_www_form(value.compact), "CONTENT_TYPE" => type }
      when "multipart/form-data" then @helpers.multipart(parts(schema, value))
      else { input: value.to_s, "CONTENT_TYPE" => type }
      end
    end

    def parts(schema, value)
      properties = @examples.resolve(schema).fetch("properties", {})
      value.flat_map do |name, each|
        file = JSON.generate(properties.fetch(name)).include?("contentMediaType")
        Array(each).map { |item| [name, file ? ["a.txt", "x", "text/plain"] : item.to_s] }
      end
    end
  end

  # Holds an answer against the document.
  class Contract
    def initialize(document)
      @document = document
      @validator = JSONSchemer.openapi(document)
    end

    # @return [String, nil] where the answer departs from the document
    def problem(template, verb, response)
      listed = @document.dig("paths", template, verb, "responses", response.status.to_s) or
        return "answered #{response.status}, which the document does not list (#{@document.dig('paths', template, verb, 'responses').keys.join(', ')})"

      pointer = ["paths", template, verb, "responses", response.status.to_s]
      missing = listed.fetch("headers", {}).select { |name, header| header["required"] && !response.headers.key?(name.downcase) }.keys
      return "answered #{response.status} without the required #{missing.join(', ')}" unless missing.empty?

      content(listed["content"], pointer, response)
    end

    private

    def content(content, pointer, response)
      body = response.body
      return (body.empty? ? nil : "answered #{response.status} with a body where the document has none: #{body[0, 120]}") if content.nil?

      type = response.headers["content-type"].to_s.split(";").first.to_s.strip.downcase
      media = content[type] or return "answered #{response.status} as #{type.inspect}, listed: #{content.keys.join(', ')}"
      return nil unless media["schema"] && JSON_TYPE.match?(type)

      errors = @validator.ref(fragment([*pointer, "content", type, "schema"])).validate(JSON.parse(body)).first(2).map { |error| error["error"] }
      errors.empty? ? nil : "answered #{response.status} with a body that is not the documented one: #{errors.join('; ')}: #{body[0, 200]}"
    end

    # A JSON Pointer as a URI fragment (`/items/{id}` is `~1items~1%7Bid%7D`).
    def fragment(parts)
      "#/#{parts.map { |part| part.gsub('~', '~0').gsub('/', '~1').b.gsub(/[^A-Za-z0-9._~-]/n) { |byte| format('%%%02X', byte.ord) } }.join('/')}"
    end
  end

  RSpec.describe "responses and their document" do
    before do
      { "ParametersFixture" => "parameters_endpoint.rb", "OperationsFixture" => "operations_endpoint.rb", "ErrorsFixture" => "errors_endpoint.rb",
        "SecurityFixture" => "security/endpoint.rb" }.each { |name, file| load fixture(file) unless Object.const_defined?(name) }
    end

    # Asks every operation of `app` every way {Requests} knows, with each of the credentials
    # (`credentials` is called before each request: it may put the app back as it was).
    # @return [Array(Array<String>, Hash)] the departures, and the statuses each operation answered
    def answers(app, stack: app, credentials: -> { [{}] })
      document = app.openapi
      contract = Contract.new(document)
      found = []
      reached = Hash.new { |hash, key| hash[key] = [] }
      document["paths"].each do |template, item|
        item.each do |verb, operation|
          Requests.new(document, template, operation, self).each do |sent|
            credentials.call.each do |credential|
              response = request(stack, verb, sent.path, env: credential.merge(sent.env))
              reached["#{verb.upcase} #{template}"] |= [response.status]
              wrong = contract.problem(template, verb, response) or next
              found << "#{verb.upcase} #{template} (#{sent.what}): #{wrong}"
            end
          end
        end
      end
      [found.uniq, reached]
    end

    def succeeded(reached) = reached.count { |_operation, statuses| statuses.any?(200..399) }

    # OpenAPI 3.1.0's schema wants an absolute tokenUrl (`format: uri`; 3.1.1 takes a relative one). The
    # fixtures' are relative to the app, so a flow fails there, and with it its scheme's `flows`.
    def invalid(document)
      errors = JSONSchemer.openapi(document).validate.map { |error| error.slice("error", "data_pointer") }
      relative = errors.select { |error| error["data_pointer"].match?(%r{/flows/\w+/(?:token|refresh|authorization)Url\z}) && error["error"].include?("format: uri") }
      errors - relative - errors.select { |error| relative.any? { |url| url["data_pointer"].start_with?("#{error['data_pointer']}/") } }
    end

    it "has documents that are OpenAPI 3.1" do
      [Shop.app(strict: false), ParametersFixture::App.new, OperationsFixture::App.new, ErrorsFixture::App.new, SecurityFixture::App.new].each do |app|
        expect(invalid(app.openapi)).to eq([])
      end
    end

    describe "the shop" do
      let(:app) { Shop.app(strict: false) }
      let(:stack) { with_session(app) }

      around do |example|
        Shop::Store.instance.reset!
        example.run
        Shop::Store.instance.reset!
      end

      def token(email)
        signed_in = request(stack, :post, "/auth/token", env: { params: { username: email, password: "secret" } })
        { "HTTP_AUTHORIZATION" => "Bearer #{body_of(signed_in).fetch('access_token')}" }
      end

      # Every request finds the shop as it was seeded: an earlier one may have deleted what it asks for.
      def everyone
        Shop::Store.instance.reset!
        [{}, token("bob@example.com"), token("ann@example.com")]
      end

      it "answers what its document says: to no one, to a customer and to its admin" do
        found, reached = answers(app, stack: stack, credentials: -> { everyone })
        expect(found.first(20)).to eq([])
        expect(reached.size).to eq(app.openapi["paths"].sum { |_path, item| item.size })
        # The rest need what an example made from a schema does not have: a password, an order, an
        # image, text that matches a pattern.
        expect(succeeded(reached)).to be >= 29
      end
    end

    it "the errors app answers what its document says" do
      found, reached = answers(ErrorsFixture::App.new)
      expect(found.first(20)).to eq([])
      expect(succeeded(reached)).to eq(reached.size)
    end

    it "the security app answers what its document says, with credentials and without" do
      credentials = [{}, { "HTTP_AUTHORIZATION" => "Bearer good-me-items-status-read-admin", "HTTP_X_KEY" => "k", "puma.peercert" => "certificate" },
                     { "HTTP_AUTHORIZATION" => "Basic #{['user:pass'].pack('m0')}" }]
      found, reached = answers(SecurityFixture::App.new, credentials: -> { credentials })
      expect(found.first(20)).to eq([])
      expect(succeeded(reached)).to be >= 13 # of 19: the rest need a cookie, or two credentials in one header
    end

    # These two fixtures are written for their documents; their actions return placeholders, and a
    # response that does not match its schema is the 500 the document lists.
    it "the parameters app and the operations app answer what their documents say" do
      [ParametersFixture::App.new, OperationsFixture::App.new].each do |app|
        found, = answers(app)
        expect(found.first(20)).to eq([])
      end
    end
  end
end
