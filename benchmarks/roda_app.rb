# frozen_string_literal: true

# The request benchmark app (benchmarks/apps.rb) written by hand in Roda: the same 57 routes, the
# same checks and the same responses, byte for byte, with no adornment code. Each route reads,
# casts and validates its inputs inline and builds its 422/401/404 bodies itself, the way a
# hand-written Rack app would. Loaded by benchmarks/requests.rb with IMPL=roda, and by
# spec/api/roda_benchmark_spec.rb, which checks it answers like the adornment-api app.
#
# Work it does not do that adornment-api does: response validation (adornment-api casts every
# output against its declared model before serializing it); the Roda app serializes its Hashes as
# they are.
require "json"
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
    int_type: "Input should be a valid integer",
    int_parsing: "Input should be a valid integer, unable to parse string as an integer",
    int_from_float: "Input should be a valid integer, got a number with a fractional part",
    float_type: "Input should be a valid number",
    float_parsing: "Input should be a valid number, unable to parse string as a number",
    finite_number: "Input should be a finite number"
  }.freeze
  INT_MESSAGE = MESSAGES.fetch(:int_parsing)
  DIMS_CLASS = "BenchApps::DimsIn"
  INTEGER_TEXT = /\A[+-]?[0-9]+\z/
  FLOAT_TEXT = /\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z/
  QUERY_ERRORS = %i[ParameterTypeError InvalidParameterError QueryLimitError]
                 .select { |name| Rack::QueryParser.const_defined?(name) }.map { |name| Rack::QueryParser.const_get(name) }.freeze
  STRING_MESSAGE = "Input should be a valid string"
  MODEL_MESSAGE = "Input should be a valid dictionary or object to extract fields from"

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
          text = r.body&.read.to_s # Rack 3 leaves rack.input out without a body
          next invalid([{ type: "missing", loc: ["body"], msg: "Field required", input: nil }]) if text.strip.empty?

          media = r.media_type
          unless media&.match?(JSON_MEDIA)
            next invalid([{ type: "media_type", loc: ["body"], msg: "Expected application/json, got #{media.inspect}", input: nil }])
          end

          begin
            data = JSON.parse(text)
          rescue JSON::ParserError => e
            next invalid([{ type: "json_invalid", loc: ["body"], msg: "JSON decode error", input: nil,
                            ctx: { error: e.message.lines.first.strip } }])
          end
          next invalid([{ type: "model_attributes_type", loc: ["body"], msg: MODEL_MESSAGE, input: data }]) unless data.is_a?(Hash)

          errors = []
          if !data.key?("name") then errors << missing(%w[body name], data)
          elsif (name = string(data["name"])).nil?
            errors << { type: "string_type", loc: %w[body name], msg: STRING_MESSAGE, input: data["name"] }
          end
          if data.key?("price")
            price, failed = float(data["price"])
            errors << type_error(failed, %w[body price], data["price"]) if failed
          else
            errors << missing(%w[body price], data)
          end
          if data.key?("tags")
            tags = data["tags"]
            if tags.is_a?(Array)
              tags = tags.each_with_index.map do |tag, index|
                string(tag) || (errors << { type: "string_type", loc: ["body", "tags", index], msg: STRING_MESSAGE, input: tag })
              end
            else
              errors << { type: "list_type", loc: %w[body tags], msg: "Input should be a valid list", input: tags }
            end
          end
          if !data.key?("dims") then errors << missing(%w[body dims], data)
          elsif !(dims = data["dims"]).is_a?(Hash)
            errors << { type: "model_type", loc: %w[body dims], msg: "Input should be a valid dictionary or instance of #{DIMS_CLASS}",
                        input: dims, ctx: { class_name: DIMS_CLASS } }
          else
            %w[w h].each do |key|
              if dims.key?(key)
                _, failed = integer(dims[key])
                errors << type_error(failed, ["body", "dims", key], dims[key]) if failed
              else
                errors << missing(["body", "dims", key], dims)
              end
            end
          end
          note = data["note"]
          errors << { type: "string_type", loc: %w[body note], msg: STRING_MESSAGE, input: note } unless note.nil? || string(note)
          next invalid(errors) unless errors.empty?

          json(201, JSON.generate(id: 11, name: name, price: price, tags: tags || []))
        end
        not_allowed("POST")
      end

      r.is String do |raw|
        r.get do
          id, failed = integer(raw)
          next invalid([type_error(failed, %w[path id], raw)]) if failed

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
            next invalid([{ type: "query_invalid", loc: ["query"], msg: "Malformed query string: #{e.message}", input: nil }])
          end
          errors = []
          q = query["q"]
          q = q.last if q.is_a?(Array)
          q = "" if q.nil? && query.key?("q") # `?q` is an empty value, not an absent one
          limit = query.fetch("limit", 10)
          limit = limit.last if limit.is_a?(Array)
          limit = "" if limit.nil?
          if limit.is_a?(String)
            cast, failed = integer(limit)
            if failed
              errors << type_error(failed, %w[query limit], limit)
            elsif cast > 100
              errors << { type: "less_than_equal", loc: %w[query limit], msg: "Input should be less than or equal to 100",
                          input: limit, ctx: { le: 100 } }
            else
              limit = cast
            end
          end
          tags = [*query["tags"], *query["tags[]"]].map { |tag| tag || "" }
          next invalid(errors) unless errors.empty?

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
          errors = []
          errors << type_error(office_failed, %w[path office_id], raw_office) if office_failed
          errors << type_error(service_failed, %w[path service_id], raw_service) if service_failed
          next invalid(errors) unless errors.empty?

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
            next invalid([type_error(failed, %w[path id], raw)]) if failed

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

    def invalid(details)
      json(422, JSON.generate(detail: details.map { |d| { loc: d[:loc], msg: d[:msg], type: d[:type], **(d[:ctx] ? { ctx: d[:ctx] } : {}) } }))
    end

    def not_allowed(allow)
      response[ALLOW] = allow
      json(405, NOT_ALLOWED)
    end

    def unauthorized(challenge)
      response[WWW_AUTHENTICATE] = challenge
      json(401, NOT_AUTHENTICATED)
    end

    def missing(loc, input) = { type: "missing", loc: loc, msg: "Field required", input: input }

    # The bearer token: nil unless the header is "Bearer <token>" with a token
    def bearer_token
      raw = env["HTTP_AUTHORIZATION"]
      return nil if raw.nil? || raw.empty?

      scheme, _, token = raw.partition(" ")
      token = token.strip
      scheme.downcase == "bearer" && !token.empty? ? token : nil
    end

    def type_error(type, loc, input) = { type: type.to_s, loc: loc, msg: MESSAGES.fetch(type), input: input }

    # adornment-model's lax rules, for text and JSON values alike: explicit grammars.
    # [value, nil], or [nil, error type] when the value does not convert.
    def integer(value)
      case value
      when Integer then [value, nil]
      when String then INTEGER_TEXT.match?(value) ? [Integer(value, 10), nil] : [nil, :int_parsing]
      when Float
        return [nil, :finite_number] unless value.finite?

        value == value.floor ? [value.to_i, nil] : [nil, :int_from_float]
      else [nil, :int_type]
      end
    end

    def float(value)
      case value
      when Integer then [value.to_f, nil]
      when Float then value.finite? ? [value, nil] : [nil, :finite_number]
      when String
        return [nil, :float_parsing] unless FLOAT_TEXT.match?(value)

        number = Float(value.sub(/\A([+-]?)\./, '\10.').sub(/\.(?![0-9])/, ".0"))
        number.finite? ? [number, nil] : [nil, :finite_number]
      else [nil, :float_type]
      end
    end

    def string(value) = value.is_a?(String) ? value : nil
  end

  APP = App.freeze.app
end
