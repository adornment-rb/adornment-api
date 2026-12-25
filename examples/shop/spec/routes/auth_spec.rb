# frozen_string_literal: true

RSpec.describe Shop::AuthEndpoint do
  describe "POST /auth/login" do
    it "signs in with a session cookie and answers the user" do
      post_json "/auth/login", { email: "ANN@example.com", password: "secret" }
      expect(body).to include("id" => 1, "email" => "ann@example.com", "role" => "admin")
      expect(last_response.headers["set-cookie"].downcase).to start_with("#{Shop::SESSION_KEY}=").and include("httponly") # Rack 2: HttpOnly
      get "/users/me"
      expect(body["name"]).to eq("Ann")
    end

    it "refuses wrong credentials" do
      post_json "/auth/login", { email: "ann@example.com", password: "nope" }
      expect([status, body]).to eq([401, { "code" => "invalid_credentials", "message" => "Email or password is incorrect" }])
      post_json "/auth/login", { email: "nobody@example.com", password: "secret" }
      expect(status).to eq(401)
    end

    it "validates the body" do
      post_json "/auth/login", { email: "ann@example.com", remember: true }
      expect(errors).to contain_exactly(["missing", %w[body password]], ["extra_forbidden", %w[body remember]])
    end

    it "throttles a client after five failures (429 with Retry-After); a success clears the count" do
      4.times { post_json "/auth/login", { email: "ann@example.com", password: "nope" } }
      sign_in
      5.times { post_json "/auth/login", { email: "ann@example.com", password: "nope" } }
      post_json "/auth/login", { email: "ann@example.com", password: "secret" }
      expect([status, last_response.headers["retry-after"], body["code"]]).to eq([429, "60", "too_many_attempts"])
    end
  end

  describe "POST /auth/token" do
    it "issues a bearer token (OAuth2 password flow) with every scope the user may have" do
      post "/auth/token", { username: "bob@example.com", password: "secret" }
      expect(body).to include("token_type" => "bearer", "scope" => "items orders")
      use_token(body["access_token"])
      get "/users/me"
      expect(body["email"]).to eq("bob@example.com")
    end

    it "grants only the scopes asked for that the user may have" do
      post "/auth/token", { username: "bob@example.com", password: "secret", scope: "orders admin" }
      expect(body["scope"]).to eq("orders")
      post "/auth/token", { username: "ann@example.com", password: "secret", scope: "admin" }
      expect(body["scope"]).to eq("admin")
    end

    it "refuses wrong credentials and a missing form field, and shares the login throttle" do
      post "/auth/token", { username: "bob@example.com", password: "nope" }
      expect(status).to eq(401)
      post "/auth/token", { username: "bob@example.com" }
      expect(errors).to eq([["missing", %w[body password]]])
      5.times { post "/auth/token", { username: "bob@example.com", password: "nope" } }
      post "/auth/token", { username: "bob@example.com", password: "secret" }
      expect(status).to eq(429)
    end
  end

  describe "POST /auth/google" do
    def unauthorized(detail) = [401, { "code" => "unauthorized", "message" => detail }]

    it "signs a Google account in with the session cookie, as a new customer the first time" do
      use_token(google_token("Carol@gmail.com"))
      post "/auth/google"
      expect([status, body]).to eq([200, { "id" => 3, "email" => "Carol@gmail.com", "name" => "Carol", "role" => "customer", "addresses" => {} }])
      expect(last_response.headers["set-cookie"].downcase).to start_with("#{Shop::SESSION_KEY}=")
      header "Authorization", nil # the session is enough from here on
      get "/users/me"
      expect(body["email"]).to eq("Carol@gmail.com")
      use_token(google_token("carol@gmail.com"))
      post "/auth/google"
      expect([body["id"], store.users.size]).to eq([3, 3])
    end

    it "signs in the user who already has the email address, with their role" do
      use_token(google_token("ann@example.com"))
      post "/auth/google"
      expect(body).to include("id" => 1, "role" => "admin")
    end

    it "gives an account from Google no password to sign in with" do
      use_token(google_token("carol@gmail.com"))
      post "/auth/google"
      header "Authorization", nil
      post "/auth/logout"
      post_json "/auth/login", { email: "carol@gmail.com", password: "" }
      expect(status).to eq(401)
    end

    it "refuses a request without a token, and a token Google does not know" do
      post "/auth/google"
      expect([status, last_response.headers["www-authenticate"], body]).to eq([401, "Bearer", { "detail" => "Not authenticated" }])
      use_token("ya29.unknown")
      post "/auth/google"
      expect([status, body]).to eq(unauthorized("Not a Google token for this shop"))
    end

    it "refuses a token Google issued to another app" do
      use_token(google_token("ann@example.com", aud: "other.apps.googleusercontent.com"))
      post "/auth/google"
      expect([status, body]).to eq(unauthorized("Not a Google token for this shop"))
      get "/users/me"
      expect(status).to eq(401)
    end

    it "refuses a token without the scopes, and an email address Google has not verified" do
      use_token(google_token("ann@example.com", scope: "openid"))
      post "/auth/google"
      expect([status, body]).to eq(unauthorized("The token does not grant: https://www.googleapis.com/auth/userinfo.email"))
      use_token(google_token("ann@example.com", email_verified: "false"))
      post "/auth/google"
      expect([status, body]).to eq(unauthorized("Google has not verified this email address"))
    end

    it "answers 503 with Retry-After when Google cannot be reached" do
      ShopHelpers::GOOGLE.down = true
      use_token(google_token("ann@example.com"))
      post "/auth/google"
      expect([status, last_response.headers["retry-after"], body["message"]]).to eq([503, "30", "Google could not be reached"])
    end

    it "is no credential for the shop's other operations" do
      use_token(google_token("ann@example.com"))
      get "/users/me"
      expect(status).to eq(401)
    end

    it "accepts no token, and asks Google nothing, when the shop has no client at Google" do
      stub_const("Shop::GOOGLE_CLIENT_ID", nil)
      ShopHelpers::GOOGLE.down = true # asking would be a 503
      use_token(google_token("ann@example.com", aud: nil))
      post "/auth/google"
      expect([status, body]).to eq(unauthorized("Not a Google token for this shop"))
    end

    it "tells Swagger UI to sign in at Google as the shop's client, with PKCE" do
      get "/docs"
      sent = JSON.parse(last_response.body[/window\.ui\.initOAuth\((.*?)\);/, 1])
      scopes = Shop::Schemes::GOOGLE_SCOPES.keys
      expect(sent).to eq("clientId" => Shop::GOOGLE_CLIENT_ID, "scopes" => scopes, "usePkceWithAuthorizationCodeGrant" => true)
      get "/openapi.json"
      flow = body.dig("components", "securitySchemes", "Google", "flows", "authorizationCode")
      expect(flow.values_at("authorizationUrl", "tokenUrl")).to eq(%w[https://accounts.google.com/o/oauth2/v2/auth https://oauth2.googleapis.com/token])
      expect(body.dig("paths", "/auth/google", "post", "security")).to eq([{ "Google" => Shop::Schemes::GOOGLE_SCOPES.keys }])
    end
  end

  describe "POST /auth/logout" do
    it "clears the session" do
      sign_in
      post "/auth/logout"
      expect(status).to eq(204)
      get "/users/me"
      expect(status).to eq(401)
    end

    it "answers 204 when nobody is signed in" do
      post "/auth/logout"
      expect(status).to eq(204)
    end
  end
end
