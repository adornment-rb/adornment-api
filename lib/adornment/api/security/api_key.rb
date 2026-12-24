# frozen_string_literal: true

# API key extraction from headers, query parameters, and cookies.
module Adornment
  module API
    class Security
      # API keys: `APIKeyHeader`, `APIKeyQuery`, `APIKeyCookie`. The value is the key String.
      class APIKey < Scheme
        # Class => where it reads the key, its OpenAPI `in` and how the name becomes the lookup key.
        LOCATIONS = {
          "APIKeyHeader" => [:header, "header", -> (name) { Runtime::Sources.header_key(name) }],
          "APIKeyQuery" => [:query, "query", -> (name) { name }],
          "APIKeyCookie" => [:cookie, "cookie", -> (name) { name }]
        }.freeze

        def initialize(name:, scheme_name: nil, description: nil, auto_error: true, extra: {})
          short = self.class.name.split("::").last
          read, location, key = LOCATIONS.fetch(short)
          Security.check!("#{short}.new", { name: name }, { name: :string })
          configure("#{short}.new", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra },
                    read: read, key: key.call(name).freeze, parse: :value, challenge: "APIKey",
                    openapi: { type: "apiKey", "in" => location, "name" => name })
        end
      end

      class APIKeyHeader < APIKey; end
      class APIKeyQuery < APIKey; end
      class APIKeyCookie < APIKey; end
    end
  end
end
