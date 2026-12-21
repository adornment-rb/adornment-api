# frozen_string_literal: true

module Adornment
  module API
    # Shared credential readers, parsers, and security scheme configuration.
    class Security
      # The raw credential of a request, by where a scheme reads it.
      READERS = {
        header: -> (request, key) { request.get_header(key) },
        query: lambda do |request, key|
          data = Runtime::Sources.query(request.env)
          data.is_a?(Hash) ? Array(data[key]).last : nil # Starlette's query_params.get: the last value
        end,
        cookie: -> (request, key) { request.cookies[key] },
        authorization: -> (request, _key) { request.get_header("HTTP_AUTHORIZATION") }
      }.freeze

      MISSING = Object.new.freeze

      # Splits the authorization scheme from its credentials: "Bearer abc" => ["Bearer", "abc"].
      split = lambda do |value|
        scheme, _, param = value.to_s.partition(" ")
        [scheme, param.strip]
      end
      blank = -> (value) { value.nil? || value.empty? }
      basic = lambda do |param, scheme|
        data = param.delete("^A-Za-z0-9+/=").unpack1("m0") # b64decode discards other characters
        raise NotAuthenticated, scheme.challenge unless data.ascii_only?

        username, separator, password = data.force_encoding(Encoding::UTF_8).partition(":")
        raise NotAuthenticated, scheme.challenge if separator.empty?

        HTTPBasicCredentials.new(username: username, password: password)
      rescue ArgumentError
        raise NotAuthenticated, scheme.challenge
      end

      # How a scheme turns the raw credential into its value (MISSING: answer 401 or nil).
      # Malformed Basic credentials produce HTTP 401 even with `auto_error: false`.
      PARSERS = {
        value: -> (raw, _scheme) { blank.call(raw) ? MISSING : raw },
        credentials: lambda do |raw, scheme|
          name, credentials = split.call(raw)
          expected = scheme.expected_scheme
          next MISSING if blank.call(raw) || name.empty? || credentials.empty?
          next MISSING if expected && name.downcase != expected

          HTTPAuthorizationCredentials.new(scheme: name, credentials: credentials)
        end,
        bearer_token: lambda do |raw, _scheme|
          name, token = split.call(raw)
          blank.call(raw) || name.downcase != "bearer" ? MISSING : token
        end,
        basic: lambda do |raw, scheme|
          name, param = split.call(raw)
          blank.call(raw) || name.downcase != "basic" ? MISSING : basic.call(param, scheme)
        end
      }.freeze

      # A security scheme: created once, kept in a constant, and named in `Security[...]`,
      # `Dep[...]` or `dependencies:`. Frozen. Every scheme is configured by data (a reader, a
      # parser, a challenge and an OpenAPI entry), so they share one extraction path.
      class Scheme
        # @return [String] the `components.securitySchemes` key (default: the class name)
        attr_reader :scheme_name
        # @return [String, nil]
        attr_reader :description
        # @return [Boolean] whether missing credentials are a 401 (true) or nil (false)
        attr_reader :auto_error
        # @return [Hash] the `components.securitySchemes` entry (frozen, string keys)
        attr_reader :openapi
        # @return [String] the `WWW-Authenticate` challenge of a 401
        attr_reader :challenge
        # @api private
        attr_reader :expected_scheme
        # @api private
        # @return [Array(Symbol, String), nil] the query or cookie name the scheme reads, as
        #   [source, name]; nil for header and Authorization schemes
        attr_reader :claims

        # Extracts credentials from the request using the configured reader and parser.
        # @param request [::Rack::Request]
        # @return [Object, nil] the value; nil when it is missing and `auto_error` is false
        # @raise [NotAuthenticated] when it is missing and `auto_error` is true, or malformed
        def call(request)
          value = @parser.call(@reader.call(request, @key), self)
          return value unless value.equal?(MISSING)
          raise NotAuthenticated, @challenge if @auto_error

          nil
        end

        def inspect = "#<#{self.class.name} #{@scheme_name}>"
        alias to_s inspect

        private

        # The one setup of every scheme. Freezes it.
        # @param read [Symbol] a {READERS} key; `key` is what it reads (header env key, query or cookie name)
        # @param parse [Symbol] a {PARSERS} key
        def configure(label, options, read:, key:, parse:, challenge:, openapi:, expected_scheme: nil)
          Security.check!(label, options, { scheme_name: :optional_string, description: :optional_string, auto_error: :boolean })
          @scheme_name = (options[:scheme_name] || self.class.name.split("::").last).dup.freeze
          @description = options[:description]&.dup&.freeze
          @auto_error = options[:auto_error]
          @reader = READERS.fetch(read)
          @key = key
          @parser = PARSERS.fetch(parse)
          @challenge = challenge.freeze
          @expected_scheme = expected_scheme
          @claims = %i[query cookie].include?(read) ? [read, key].freeze : nil
          @openapi = Adornment.immutable_copy({ "type" => openapi.fetch(:type), "description" => @description, **openapi.except(:type) }.compact)
          freeze
        end
      end
    end
  end
end
