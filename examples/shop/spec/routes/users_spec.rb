# frozen_string_literal: true

RSpec.describe Shop::UsersEndpoint do
  describe "POST /users" do
    it "registers a customer" do
      post_json "/users", { email: "cy@example.com", name: "Cy", password: "longenough" }
      expect([status, body]).to eq([201, { "id" => 3, "email" => "cy@example.com", "name" => "Cy", "role" => "customer", "addresses" => {} }])
      post_json "/auth/login", { email: "cy@example.com", password: "longenough" }
      expect(status).to eq(200)
    end

    it "refuses a taken email, whatever its case" do
      post_json "/users", { email: "ANN@example.com", name: "A", password: "longenough" }
      expect([status, body]).to eq([409, { "code" => "taken", "message" => "ANN@example.com is already taken", "value" => "ANN@example.com" }])
    end

    it "collects every invalid field, unknown ones included" do
      post_json "/users", { email: "nope", name: "", password: "short", admin: true }
      expect(errors).to contain_exactly(
        ["string_pattern_mismatch", %w[body email]], ["string_too_short", %w[body name]],
        ["string_too_short", %w[body password]], ["extra_forbidden", %w[body admin]]
      )
    end
  end

  describe "GET /users/me" do
    it "answers the signed-in user, by session, token or API key" do
      as_bob
      get "/users/me"
      expect(body).to eq("id" => 2, "email" => "bob@example.com", "name" => "Bob", "role" => "customer",
                         "addresses" => { "home" => ShopHelpers::ADDRESS_JSON })
    end

    it "answers 401 with a Bearer challenge when nobody is signed in or the credentials are wrong" do
      get "/users/me"
      expect([status, last_response.headers["www-authenticate"], body["code"]]).to eq([401, "Bearer", "unauthorized"])
      header "X-API-Key", "wrong"
      get "/users/me"
      expect(status).to eq(401)
      header "X-API-Key", nil
      use_token("forged")
      get "/users/me"
      expect(status).to eq(401)
    end
  end

  describe "PATCH /users/me" do
    before { as_bob }

    it "changes only the fields sent; addresses replace them all" do
      patch_json "/users/me", { addresses: { office: ShopHelpers::ADDRESS.merge(city: "Lviv") } }
      expect(body).to include("name" => "Bob", "addresses" => { "office" => ShopHelpers::ADDRESS_JSON.merge("city" => "Lviv") })
      patch_json "/users/me", { name: "Robert" }
      expect(body).to include("name" => "Robert", "addresses" => { "office" => ShopHelpers::ADDRESS_JSON.merge("city" => "Lviv") })
    end

    it "locates a failure inside the map of addresses" do
      patch_json "/users/me", { addresses: { home: ShopHelpers::ADDRESS.merge(zip: "1"), work: { city: "Kyiv" } } }
      expect(errors).to contain_exactly(
        ["string_pattern_mismatch", %w[body addresses home zip]], ["missing", %w[body addresses work line1]],
        ["missing", %w[body addresses work zip]]
      )
      expect(store.users[2].addresses.keys).to eq(["home"])
    end

    it "keeps address labels as sent (the app's declared casing), locating errors as sent" do
      patch_json "/users/me", { addresses: { "homeOffice" => ShopHelpers::ADDRESS } }
      expect(body["addresses"]).to eq("homeOffice" => ShopHelpers::ADDRESS_JSON)
      expect(store.users[2].addresses.keys).to eq(["homeOffice"])
      patch_json "/users/me", { addresses: { "Summer-House" => ShopHelpers::ADDRESS.merge(zip: "1") } }
      expect(errors).to eq([["string_pattern_mismatch", %w[body addresses Summer-House zip]]])
    end

    it "needs a signed-in user" do
      header "X-API-Key", nil
      patch_json "/users/me", { name: "X" }
      expect(status).to eq(401)
    end
  end

  describe "GET /users/{id}" do
    let(:account) { %w[id email name role addresses] }

    it "shows a whole account to its user and to admins" do
      as_bob
      get "/users/2"
      expect(body.keys).to eq(account)
      header "X-API-Key", nil
      sign_in
      get "/users/2"
      expect(body.keys).to eq(account)
    end

    it "shows only the public part to others" do
      get "/users/2"
      expect(body).to eq("id" => 2, "name" => "Bob")
      as_bob
      get "/users/1"
      expect(body).to eq("id" => 1, "name" => "Ann")
    end

    it "answers 404 and 422 for missing and invalid ids" do
      get "/users/9"
      expect([status, body["resource"]]).to eq([404, "user"])
      get "/users/me2"
      expect(errors).to eq([["int_parsing", %w[path id]]])
    end
  end
end
