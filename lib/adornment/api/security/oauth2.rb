# frozen_string_literal: true

# OAuth2 schemes and forms for password-flow and authorization-code token requests.
module Adornment
  module API
    class Security
      # OAuth2 flow => its OpenAPI name and required fields.
      FLOWS = {
        implicit: ["implicit", %i[authorization_url]],
        password: ["password", %i[token_url]],
        client_credentials: ["clientCredentials", %i[token_url]],
        authorization_code: ["authorizationCode", %i[authorization_url token_url]]
      }.freeze
      FLOW_FIELDS = { refresh_url: "refreshUrl", scopes: "scopes", authorization_url: "authorizationUrl", token_url: "tokenUrl" }.freeze

      # OAuth2 with any flows (snake_case keys: `password: { token_url:, refresh_url:, scopes: }`,
      # `authorization_code: { authorization_url:, token_url: }`, `implicit:`, `client_credentials:`).
      # The value is the whole `Authorization` header; the subclasses return the bearer token.
      class OAuth2 < Scheme
        def initialize(flows: {}, scheme_name: nil, description: nil, auto_error: true, extra: {})
          oauth2("OAuth2.new", flows, { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra }, :value)
        end

        private

        def oauth2(label, flows, options, parse)
          Security.check!(label, { flows: flows }, { flows: :flows })
          configure(label, options, read: :authorization, key: nil, parse: parse, challenge: "Bearer",
                                    openapi: { type: "oauth2", "flows" => openapi_flows(label, flows) })
        end

        def openapi_flows(label, flows)
          FLOWS.each_with_object({}) do |(flow, (name, required)), out|
            fields = flows[flow] or next
            unless fields.is_a?(Hash) && (fields.keys - [:refresh_url, :scopes, *required]).empty?
              takes = [*required, :refresh_url, :scopes].map { |k| "#{k}:" }.join(", ")
              raise ArgumentError, "#{label} flows: #{flow}: takes #{takes}, got #{fields.inspect}"
            end

            Security.check!("#{label} flows: #{flow}:", fields, required.to_h { |k| [k, :string] }.merge(refresh_url: :optional_string))
            Security.check!("#{label} flows: #{flow}:", { scopes: fields.fetch(:scopes, {}) }, { scopes: :scopes })
            flow_fields = { refresh_url: fields[:refresh_url], scopes: fields.fetch(:scopes, {}), **fields.slice(*required) }
            out[name] = flow_fields.compact.to_h { |key, value| [FLOW_FIELDS.fetch(key), value] }
          end
        end
      end

      # OAuth2 password flow; extracts the bearer token as a String.
      class OAuth2PasswordBearer < OAuth2
        def initialize(token_url:, scopes: {}, refresh_url: nil, scheme_name: nil, description: nil, auto_error: true, extra: {})
          oauth2("OAuth2PasswordBearer.new", { password: { token_url: token_url, refresh_url: refresh_url, scopes: scopes } },
                 { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra }, :bearer_token)
        end
      end

      # OAuth2 authorization code flow; the value is the bearer token String.
      class OAuth2AuthorizationCodeBearer < OAuth2
        def initialize(authorization_url:, token_url:, refresh_url: nil, scopes: {}, scheme_name: nil, description: nil,
                       auto_error: true, extra: {})
          flow = { authorization_url: authorization_url, token_url: token_url, refresh_url: refresh_url, scopes: scopes }
          oauth2("OAuth2AuthorizationCodeBearer.new", { authorization_code: flow },
                 { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra }, :bearer_token)
        end
      end

      # The form fields of an OAuth2 password-flow token request, declared as a
      # dependency class whose constructor reads the form:
      #
      #   Post "/token"
      #   Output TokenOut
      #   Params form: Dep[Security::OAuth2PasswordRequestForm], users: Dep[Users]
      #   def token(form:, users:) = ...
      #
      # `grant_type` is optional (when sent, it must be "password": its `pattern:`); `scope` is split
      # into `scopes`.
      class OAuth2PasswordRequestForm
        include Deps[]

        GRANT_TYPE = /\Apassword\z/

        # @return [String, nil]
        attr_reader :grant_type
        # @return [String]
        attr_reader :username
        # @return [String]
        attr_reader :password
        # @return [Array<String>] `scope` split on spaces
        attr_reader :scopes
        # @return [String, nil]
        attr_reader :client_id
        # @return [String, nil]
        attr_reader :client_secret

        Params grant_type: Form[Optional[String], default: nil, pattern: GRANT_TYPE],
               username: Form[String],
               password: Form[String, json_schema_extra: { format: "password" }],
               scope: Form[String, default: ""],
               client_id: Form[Optional[String], default: nil],
               client_secret: Form[Optional[String], default: nil, json_schema_extra: { format: "password" }]
        def initialize(grant_type:, username:, password:, scope:, client_id:, client_secret:)
          @grant_type = grant_type
          @username = username
          @password = password
          @scopes = scope.split.freeze
          @client_id = client_id
          @client_secret = client_secret
        end

        def inspect = "#<#{self.class.name} username=#{@username.inspect} scopes=#{@scopes.inspect}>"
      end

      # {OAuth2PasswordRequestForm} with `grant_type` required, as the OAuth2 spec says.
      class OAuth2PasswordRequestFormStrict < OAuth2PasswordRequestForm
        Params grant_type: Form[String, pattern: GRANT_TYPE],
               username: Form[String],
               password: Form[String, json_schema_extra: { format: "password" }],
               scope: Form[String, default: ""],
               client_id: Form[Optional[String], default: nil],
               client_secret: Form[Optional[String], default: nil, json_schema_extra: { format: "password" }]
        # Redefined so that its own `Params` (grant_type required) attach to it.
        def initialize(grant_type:, username:, password:, scope:, client_id:, client_secret:) = super # rubocop:disable Lint/UselessMethodDefinition
      end

      # The form fields of an OAuth2 authorization code token request: the client exchanges the code
      # it was redirected back with for a token (RFC 6749, section 4.1.3; `code_verifier` is PKCE,
      # RFC 7636). A dependency class, like the password form:
      #
      #   Post "/token"
      #   Output TokenOut
      #   Params form: Dep[Security::OAuth2AuthorizationCodeRequestForm], codes: Dep[Codes]
      #   def token(form:, codes:) = ...
      #
      # `grant_type` is required and must be "authorization_code". A `code_verifier` that is sent is
      # 43 to 128 unreserved characters. The form only reads the request: that the code is known,
      # unused and this client's, that `redirect_uri` is the one it was issued for and that
      # `code_verifier` matches the stored challenge is the application's to check.
      class OAuth2AuthorizationCodeRequestForm
        include Deps[]

        GRANT_TYPE = /\Aauthorization_code\z/
        # RFC 7636, section 4.1
        CODE_VERIFIER = /\A[A-Za-z0-9\-._~]{43,128}\z/

        # @return [String]
        attr_reader :grant_type
        # @return [String]
        attr_reader :code
        # @return [String, nil]
        attr_reader :redirect_uri
        # @return [String, nil]
        attr_reader :client_id
        # @return [String, nil]
        attr_reader :client_secret
        # @return [String, nil]
        attr_reader :code_verifier

        Params grant_type: Form[String, pattern: GRANT_TYPE],
               code: Form[String, min_length: 1],
               redirect_uri: Form[Optional[String], default: nil],
               client_id: Form[Optional[String], default: nil],
               client_secret: Form[Optional[String], default: nil, json_schema_extra: { format: "password" }],
               code_verifier: Form[Optional[String], default: nil, pattern: CODE_VERIFIER]
        def initialize(grant_type:, code:, redirect_uri:, client_id:, client_secret:, code_verifier:)
          @grant_type = grant_type
          @code = code
          @redirect_uri = redirect_uri
          @client_id = client_id
          @client_secret = client_secret
          @code_verifier = code_verifier
        end

        def inspect = "#<#{self.class.name} client_id=#{@client_id.inspect} redirect_uri=#{@redirect_uri.inspect}>"
      end
    end
  end
end
