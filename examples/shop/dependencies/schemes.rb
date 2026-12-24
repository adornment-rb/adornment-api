# frozen_string_literal: true

module Shop
  # The ways to sign in, all optional here (`auto_error: false`): CurrentUser decides, so one
  # operation accepts any of them, and OpenAPI lists them all.
  # - browsers: POST /auth/login sets the Rack session cookie (config.ru);
  # - API clients: a bearer token from POST /auth/token (OAuth2 password flow), limited to scopes;
  # - scripts: an API key in the X-API-Key header.
  #
  # And one way to get the session without a password: "Sign in with Google". Google is the
  # authorization server, so its token is no credential for the shop's operations. POST /auth/google
  # takes it once, and signs the Google account's email address in with the session cookie.
  #
  # To try it, create an OAuth client ID of the type "Web application" in Google Cloud Console
  # (APIs & Services > Credentials) with
  #
  #   Authorised JavaScript origins   http://localhost:9292
  #   Authorised redirect URIs        http://localhost:9292/docs/oauth2-redirect
  #
  # and start the shop with GOOGLE_CLIENT_ID=<the client ID>. At /docs, press Authorize, enter the
  # client secret under Google (it asks a web client for it, also with PKCE), sign in, and call
  # POST /auth/google: GET /users/me then answers your account.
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

    # Google's scopes, by the names it reports for a token (`email` is its short name for the second).
    GOOGLE_SCOPES = {
      "openid" => "Know who you are",
      "https://www.googleapis.com/auth/userinfo.email" => "See your email address"
    }.freeze
    GOOGLE = Adornment::API::Security::OAuth2AuthorizationCodeBearer.new(
      authorization_url: "https://accounts.google.com/o/oauth2/v2/auth",
      token_url: "https://oauth2.googleapis.com/token",
      scopes: GOOGLE_SCOPES, scheme_name: "Google",
      description: "Sign in at Google, then call POST /auth/google to get the session cookie"
    )
  end
end
