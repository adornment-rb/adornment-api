# frozen_string_literal: true

module Shop
  # The ways to sign in, all optional here (`auto_error: false`): CurrentUser decides, so one
  # operation accepts any of them, and OpenAPI lists them all.
  # - browsers: POST /auth/login sets the Rack session cookie (config.ru);
  # - API clients: a bearer token from POST /auth/token (OAuth2 password flow), limited to scopes;
  # - scripts: an API key in the X-API-Key header.
  module Schemes
    SCOPES = {
      "items" => "Sell and change your items",
      "orders" => "Place and see your orders",
      "admin" => "Administer the shop"
    }.freeze

    SESSION = Adornment::API::Security::APIKeyCookie.new(
      name: SESSION_KEY, description: "The session cookie set by POST /auth/login", auto_error: false
    )
    BEARER = Adornment::API::Security::OAuth2PasswordBearer.new(
      token_url: "/auth/token", scopes: SCOPES, auto_error: false,
      description: "A token from POST /auth/token (email as username)"
    )
    API_KEY = Adornment::API::Security::APIKeyHeader.new(
      name: "X-API-Key", description: "A user's API key, for scripts", auto_error: false
    )
  end
end
