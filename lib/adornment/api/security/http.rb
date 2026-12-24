# frozen_string_literal: true

# HTTP authentication schemes and their credential values.
module Adornment
  module API
    class Security
      # `HTTPBasic`'s value.
      HTTPBasicCredentials = Data.define(:username, :password) do
        def inspect = "#<Adornment::API::Security::HTTPBasicCredentials username=#{username.inspect} password=[FILTERED]>"
        alias_method :to_s, :inspect
      end

      # The value of `HTTPBearer`, `HTTPDigest` and `HTTPBase`.
      HTTPAuthorizationCredentials = Data.define(:scheme, :credentials) do
        def inspect = "#<Adornment::API::Security::HTTPAuthorizationCredentials scheme=#{scheme.inspect} credentials=[FILTERED]>"
        alias_method :to_s, :inspect
      end

      # `Authorization: <scheme> ...` for any `scheme:`, compared in any case; the value is
      # `HTTPAuthorizationCredentials`.
      class HTTPBase < Scheme
        def initialize(scheme:, scheme_name: nil, description: nil, auto_error: true, extra: {})
          Security.check!("HTTPBase.new", { scheme: scheme }, { scheme: :auth_scheme })
          http("HTTPBase.new", scheme, { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra })
        end

        private

        def http(label, scheme, options, extra = {}, challenge: API.title(scheme), parse: :credentials)
          configure(label, options, read: :authorization, key: nil, parse: parse, challenge: challenge,
                                    expected_scheme: scheme.downcase.freeze, openapi: { type: "http", "scheme" => scheme, **extra })
        end
      end

      # `Authorization: Basic ...`; the value is `HTTPBasicCredentials`. `realm:` goes into the
      # `WWW-Authenticate` challenge.
      class HTTPBasic < HTTPBase
        def initialize(realm: nil, scheme_name: nil, description: nil, auto_error: true, extra: {})
          Security.check!("HTTPBasic.new", { realm: realm }, { realm: :optional_string })
          @realm = realm&.dup&.freeze
          http("HTTPBasic.new", "basic", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra },
               challenge: realm ? "Basic realm=\"#{realm.gsub(/["\\]/) { |c| "\\#{c}" }}\"" : "Basic", parse: :basic)
        end

        # @return [String, nil]
        attr_reader :realm
      end

      # `Authorization: Bearer ...`; the value is `HTTPAuthorizationCredentials`.
      class HTTPBearer < HTTPBase
        def initialize(bearer_format: nil, scheme_name: nil, description: nil, auto_error: true, extra: {})
          Security.check!("HTTPBearer.new", { bearer_format: bearer_format }, { bearer_format: :optional_string })
          http("HTTPBearer.new", "bearer", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra },
               { "bearerFormat" => bearer_format }.compact)
        end
      end

      # `Authorization: Digest ...` (no digest computation); the value is `HTTPAuthorizationCredentials`.
      class HTTPDigest < HTTPBase
        def initialize(scheme_name: nil, description: nil, auto_error: true, extra: {})
          http("HTTPDigest.new", "digest", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra })
        end
      end
    end
  end
end
