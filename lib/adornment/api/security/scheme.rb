# frozen_string_literal: true

module Adornment
  module API
    # Shared credential readers, parsers, and security scheme configuration.
    class Security
      # The raw credential of a request, by where a scheme reads it.
      READERS = {
        header: -> (request, key) { Runtime::Sources.text(request.get_header(key)) },
        query: lambda do |request, key|
          data = Runtime::Sources.query(request.env)
          data.is_a?(Hash) ? Array(data[key]).last : nil # Starlette's query_params.get: the last value
        end,
        cookie: -> (request, key) { request.cookies[key] },
        authorization: -> (request, _key) { Runtime::Sources.text(request.get_header("HTTP_AUTHORIZATION")) },
        # what the server put in the Rack env: text, or an object of its own (a certificate)
        env: lambda do |request, key|
          value = request.env[key]
          value.is_a?(String) ? Runtime::Sources.text(value) : value
        end
      }.freeze

      MISSING = Object.new.freeze

      # Splits the authorization scheme from its credentials: "Bearer abc" => ["Bearer", "abc"].
      split = lambda do |value|
        scheme, _, param = value.to_s.partition(" ")
        [scheme, param.strip]
      end
      # A value of spaces is no credential, and neither are bytes that are not text (a header may
      # hold any) or text with a NUL byte, which no parameter takes either. Only a value that starts
      # with a space is stripped to find out, so reading a credential allocates nothing.
      blank = lambda do |value|
        value.nil? || value.empty? || !value.valid_encoding? || value.include?("\0") || (value.start_with?(" ", "\t") && value.strip.empty?)
      end
      basic = lambda do |param, scheme|
        data = param.unpack1("m0").force_encoding(Encoding::UTF_8) # strict: anything that is not Base64 raises
        # RFC 7617: user-id and password are UTF-8 text
        raise NotAuthenticated, scheme.challenge if !data.valid_encoding? || data.include?("\0")

        username, separator, password = data.partition(":")
        raise NotAuthenticated, scheme.challenge if separator.empty?

        HTTPBasicCredentials.new(username: username, password: password)
      rescue ArgumentError
        raise NotAuthenticated, scheme.challenge
      end

      # How a scheme turns the raw credential into its value (MISSING: answer 401 or nil).
      # Malformed Basic credentials produce HTTP 401 even with `auto_error: false`.
      PARSERS = {
        value: -> (raw, _scheme) { blank.call(raw) ? MISSING : raw },
        object: -> (raw, _scheme) { raw.nil? || (raw.is_a?(String) && blank.call(raw)) ? MISSING : raw },
        credentials: lambda do |raw, scheme|
          next MISSING if blank.call(raw)

          name, credentials = split.call(raw)
          next MISSING if credentials.empty? || name.downcase != scheme.expected_scheme

          HTTPAuthorizationCredentials.new(scheme: name, credentials: credentials)
        end,
        bearer_token: lambda do |raw, _scheme|
          next MISSING if blank.call(raw)

          name, token = split.call(raw)
          name.downcase != "bearer" || token.empty? ? MISSING : token
        end,
        basic: lambda do |raw, scheme|
          next MISSING if blank.call(raw)

          name, param = split.call(raw)
          name.downcase == "basic" ? basic.call(param, scheme) : MISSING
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

        # @return [Boolean] whether it can answer 401: with `auto_error: false`, only malformed Basic
        #   credentials are refused
        # @api private
        def refuses? = @auto_error || @parser.equal?(PARSERS[:basic])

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
          Security.check!(label, options, { scheme_name: :optional_name, description: :optional_string, auto_error: :boolean, extra: :extensions })
          @scheme_name = (options[:scheme_name] || self.class.name.split("::").last).dup.freeze
          @description = options[:description]&.dup&.freeze
          @auto_error = options[:auto_error]
          @reader = READERS.fetch(read)
          @key = key
          @parser = PARSERS.fetch(parse)
          # The challenge is a response header's value: one line.
          if challenge.match?(/[\r\n\0]/)
            raise ArgumentError, "#{label}: the WWW-Authenticate challenge must not hold a line break or a NUL, got #{challenge.inspect}"
          end

          @challenge = challenge.freeze
          @expected_scheme = expected_scheme
          @claims = %i[query cookie].include?(read) ? [read, key].freeze : nil
          fields = { "type" => openapi.fetch(:type), "description" => @description, **openapi.except(:type) }.compact
          @openapi = Adornment.immutable_copy(fields.merge(options[:extra].transform_keys(&:to_s)))
          freeze
        end
      end
    end
  end
end
