# frozen_string_literal: true

# The request benchmark app (apps.rb) written by hand in Roda: the same 57 routes, the same checks
# and the same responses, byte for byte, with no adornment code. Each route reads and checks its
# own inputs. Measured by requests.rb with IMPL=roda; spec/api/roda_benchmark_spec.rb checks that
# it answers like the adornment-api app.
#
# What adornment-api does and this app does not: check every output against its declared model.
# This app serializes its Hashes as they are.
require "json"
require "rack/utils"
require "roda"

module RodaBench
  ITEMS = Array.new(10) { |i| { id: i + 1, name: "item#{i + 1}", price: (i + 1) * 1.5, tags: %w[a b] }.freeze }.freeze
  TOKENS = { "good" => "ann" }.freeze
  SCOPES = %w[me items].freeze

  JSON_MEDIA = %r{\Aapplication/(?:[\w.-]+\+)?json\z}i
  NOT_FOUND = JSON.generate(code: "not_found", message: "Not Found").freeze
  NOT_ALLOWED = JSON.generate(code: "method_not_allowed", message: "Method Not Allowed").freeze
  NOT_AUTHENTICATED = JSON.generate(detail: "Not authenticated").freeze
  INTERNAL_ERROR = JSON.generate(code: "internal_server_error", message: "Internal Server Error").freeze
  # The error types and messages of adornment-model's lax mode.
  MESSAGES = {
    "missing" => "Field required",
    "int_type" => "Input should be a valid integer",
    "int_parsing" => "Input should be a valid integer, unable to parse string as an integer",
    "int_from_float" => "Input should be a valid integer, got a number with a fractional part",
    "float_type" => "Input should be a valid number",
    "float_parsing" => "Input should be a valid number, unable to parse string as a number",
    "finite_number" => "Input should be a finite number",
    "less_than_equal" => "Input should be less than or equal to 100",
    "string_type" => "Input should be a valid string",
    "list_type" => "Input should be a valid list",
    "model_type" => "Input should be a valid dictionary or instance of BenchApps::DimsIn",
    "model_attributes_type" => "Input should be a valid dictionary or object to extract fields from",
    "json_invalid" => "JSON decode error"
  }.freeze
  INTEGER_TEXT = /\A[+-]?[0-9]+\z/
  FLOAT_TEXT = /\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z/
  QUERY_ERRORS = %i[ParameterTypeError InvalidParameterError QueryLimitError]
                 .select { |name| Rack::QueryParser.const_defined?(name) }.map { |name| Rack::QueryParser.const_get(name) }.freeze

  class NotFound < StandardError; end

  class Repo
    def find(id) = ITEMS.find { |item| item[:id] == id } || raise(NotFound)
    def search(q, limit) = ITEMS.select { |item| q.nil? || item[:name].include?(q) }.first(limit)
  end

  class App < Roda
    include RodaResponseHeaders # header names as Roda writes them: lower case on Rack 3 only

    WWW_AUTHENTICATE = CONTENT_TYPE == "content-type" ? "www-authenticate" : "WWW-Authenticate"

    plugin :hash_branches
    plugin :slash_path_empty # "/ping/" is "/ping", as in adornment-api
    plugin :head
    plugin :error_handler do |error|
      env["rack.errors"].puts("#{error.class}: #{error.message}")
      json(500, INTERNAL_ERROR)
    end

    route do |r|
      r.hash_branches
      not_found
    end

    hash_branch("ping") do |r|
      r.is do
        r.get { json(200, JSON.generate(ok: true)) }
        not_allowed("GET, HEAD")
      end
      not_found
    end

    hash_branch("items") do |r|
      r.is do
        r.post do
          data, problem = json_object(r)
          next invalid([problem]) if problem

          problems = []
          name, price, tags = read_item(data, problems)
          next invalid(problems) unless problems.empty?

          json(201, JSON.generate(id: 11, name: name, price: price, tags: tags))
        end
        not_allowed("POST")
      end

      r.is String do |raw|
        r.get do
          id, failed = integer(raw)
          next invalid([problem(failed, %w[path id])]) if failed

          json(200, JSON.generate(Repo.new.find(id)))
        rescue NotFound
          not_found
        end
        not_allowed("GET, HEAD")
      end
      not_found
    end

    hash_branch("search") do |r|
      r.is do
        r.get do
          begin
            query = Rack::Utils.default_query_parser.parse_query(env["QUERY_STRING"].to_s, "&")
          rescue *QUERY_ERRORS, ArgumentError => e
            next invalid([problem("query_invalid", ["query"], "Malformed query string: #{e.message}")])
          end
          problems = []
          q = last_value(query, "q")
          limit = read_limit(query, problems)
          tags = [*query["tags"], *query["tags[]"]].map { |tag| tag || "" }
          next invalid(problems) unless problems.empty?

          trace = env["HTTP_X_TRACE"]
          locale = r.cookies.fetch("locale", "en")
          items = Repo.new.search(q, limit).select { |item| tags.empty? || tags.intersect?(item[:tags]) }
          json(200, JSON.generate(items: items, total: items.size, trace: trace, locale: locale))
        end
        not_allowed("GET, HEAD")
      end
      not_found
    end

    hash_branch("me") do |r|
      r.is do
        r.get do
          token = bearer_token or next unauthorized("Bearer")
          Repo.new # CurrentUser's dependency
          json(200, JSON.generate(name: TOKENS.fetch(token), scopes: []))
        end
        not_allowed("GET, HEAD")
      end
      not_found
    end

    hash_branch("scoped") do |r|
      r.is do
        r.get do
          key = env["HTTP_X_KEY"]
          next unauthorized("APIKey") if key.nil? || key.empty? # the Audit dependency

          token = bearer_token or next unauthorized("Bearer")
          json(200, JSON.generate(name: TOKENS.fetch(token), scopes: SCOPES))
        end
        not_allowed("GET, HEAD")
      end
      not_found
    end

    hash_branch("service-name") do |r|
      r.is "offices", String, "services", String do |raw_office, raw_service|
        r.get do
          office, office_failed = integer(raw_office)
          service, service_failed = integer(raw_service)
          problems = []
          problems << problem(office_failed, %w[path office_id]) if office_failed
          problems << problem(service_failed, %w[path service_id]) if service_failed
          next invalid(problems) unless problems.empty?

          json(200, JSON.generate(office: office, service: service))
        end
        not_allowed("GET, HEAD")
      end
      not_found
    end

    50.times do |i|
      hash_branch("filler#{i}") do |r|
        r.is String do |raw|
          r.get do
            id, failed = integer(raw)
            next invalid([problem(failed, %w[path id])]) if failed

            json(200, JSON.generate(ok: id.positive?))
          end
          not_allowed("GET, HEAD")
        end
        not_found
      end
    end

    private

    def json(status, body)
      response.status = status
      response[CONTENT_TYPE] = "application/json"
      body
    end

    def not_found = json(404, NOT_FOUND)

    def invalid(problems) = json(422, JSON.generate(detail: problems))

    # One entry of a 422's `detail`.
    def problem(type, loc, msg = MESSAGES.fetch(type), ctx: nil)
      ctx ? { loc: loc, msg: msg, type: type, ctx: ctx } : { loc: loc, msg: msg, type: type }
    end

    def not_allowed(allow)
      response[ALLOW] = allow
      json(405, NOT_ALLOWED)
    end

    def unauthorized(challenge)
      response[WWW_AUTHENTICATE] = challenge
      json(401, NOT_AUTHENTICATED)
    end

    # The bearer token: nil unless the header is "Bearer <token>" with a token.
    def bearer_token
      raw = env["HTTP_AUTHORIZATION"]
      return nil if raw.nil? || raw.empty?

      scheme, _, token = raw.partition(" ")
      token = token.strip
      scheme.downcase == "bearer" && !token.empty? ? token : nil
    end

    # The JSON object of the body: [object, nil], or [nil, problem].
    def json_object(r)
      text = r.body&.read.to_s # Rack 3 leaves rack.input out without a body
      return [nil, problem("missing", ["body"])] if text.strip.empty?

      media = r.media_type
      return [nil, problem("media_type", ["body"], "Expected application/json, got #{media.inspect}")] unless media&.match?(JSON_MEDIA)

      data = JSON.parse(text)
      data.is_a?(Hash) ? [data, nil] : [nil, problem("model_attributes_type", ["body"])]
    rescue JSON::ParserError => e
      [nil, problem("json_invalid", ["body"], ctx: { error: e.message.lines.first.strip })]
    end

    # The name, price and tags of a new item; what is wrong with it goes to `problems`.
    def read_item(data, problems)
      name = data["name"]
      problems << problem(data.key?("name") ? "string_type" : "missing", %w[body name]) unless name.is_a?(String)
      price, failed = data.key?("price") ? float(data["price"]) : [nil, "missing"]
      problems << problem(failed, %w[body price]) if failed
      tags = data.fetch("tags", [])
      check_tags(tags, problems)
      data.key?("dims") ? check_dims(data["dims"], problems) : problems << problem("missing", %w[body dims])
      note = data["note"]
      problems << problem("string_type", %w[body note]) unless note.nil? || note.is_a?(String)
      [name, price, tags]
    end

    def check_tags(tags, problems)
      return problems << problem("list_type", %w[body tags]) unless tags.is_a?(Array)

      tags.each_with_index do |tag, index|
        problems << problem("string_type", ["body", "tags", index]) unless tag.is_a?(String)
      end
    end

    def check_dims(dims, problems)
      return problems << problem("model_type", %w[body dims], ctx: { class_name: "BenchApps::DimsIn" }) unless dims.is_a?(Hash)

      %w[w h].each do |key|
        _, failed = dims.key?(key) ? integer(dims[key]) : [nil, "missing"]
        problems << problem(failed, ["body", "dims", key]) if failed
      end
    end

    # The last of the values a query gives a name; "" for `?q`, nil without the name.
    def last_value(query, name)
      return unless query.key?(name)

      value = query[name]
      (value.is_a?(Array) ? value.last : value) || ""
    end

    def read_limit(query, problems)
      text = last_value(query, "limit") or return 10

      limit, failed = integer(text)
      if failed then problems << problem(failed, %w[query limit])
      elsif limit > 100 then problems << problem("less_than_equal", %w[query limit], ctx: { le: 100 })
      end
      limit
    end

    # adornment-model's lax rules, for text and JSON values alike: explicit grammars.
    # [value, nil], or [nil, error type] when the value does not convert.
    def integer(value)
      case value
      when Integer then [value, nil]
      when String then INTEGER_TEXT.match?(value) ? [Integer(value, 10), nil] : [nil, "int_parsing"]
      when Float
        return [nil, "finite_number"] unless value.finite?

        value == value.floor ? [value.to_i, nil] : [nil, "int_from_float"]
      else [nil, "int_type"]
      end
    end

    def float(value)
      case value
      when Integer then [value.to_f, nil]
      when Float then value.finite? ? [value, nil] : [nil, "finite_number"]
      when String
        return [nil, "float_parsing"] unless FLOAT_TEXT.match?(value)

        number = Float(value.sub(/\A([+-]?)\./, '\10.').sub(/\.(?![0-9])/, ".0"))
        number.finite? ? [number, nil] : [nil, "finite_number"]
      else [nil, "float_type"]
      end
    end
  end

  APP = App.freeze.app
end
