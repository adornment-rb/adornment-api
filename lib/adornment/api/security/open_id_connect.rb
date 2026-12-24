# frozen_string_literal: true

# OpenID Connect discovery and credential extraction.
module Adornment
  module API
    class Security
      # OpenID Connect; the value is the whole `Authorization` header.
      class OpenIdConnect < Scheme
        def initialize(open_id_connect_url:, scheme_name: nil, description: nil, auto_error: true, extra: {})
          Security.check!("OpenIdConnect.new", { open_id_connect_url: open_id_connect_url }, { open_id_connect_url: :string })
          configure("OpenIdConnect.new", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra },
                    read: :authorization, key: nil, parse: :value, challenge: "Bearer",
                    openapi: { type: "openIdConnect", "openIdConnectUrl" => open_id_connect_url })
        end
      end
    end
  end
end
