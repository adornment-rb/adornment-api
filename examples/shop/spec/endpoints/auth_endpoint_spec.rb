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
