# frozen_string_literal: true

RSpec.describe Shop::AdminEndpoint do
  describe "PUT /admin/read-only" do
    before { sign_in }

    it "turns read-only mode on: writes answer 503, reads and /admin still work" do
      put_json "/admin/read-only", { enabled: true }
      expect(status).to eq(204)
      post_json "/items", { name: "X", price: 1 }
      expect([status, last_response.headers["retry-after"], body["message"]]).to eq([503, "120", "The shop is read-only for maintenance"])
      get "/items"
      expect(status).to eq(200)
      put_json "/admin/read-only", { enabled: false }
      post_json "/items", { name: "X", price: 1 }
      expect(status).to eq(201)
    end

    it "keeps signing in working while read-only" do
      put_json "/admin/read-only", { enabled: true }
      post "/auth/logout"
      sign_in("bob@example.com")
      expect(status).to eq(200)
    end

    it "validates the flag" do
      put_json "/admin/read-only", { enabled: "soon" }
      expect(errors).to eq([["bool_parsing", %w[body enabled]]])
    end
  end

  describe "GET /admin/reports" do
    it "lists reported items, oldest first" do
      post "/items/1/reports", reason: "spam"
      post "/items/2/reports", reason: "other", note: "Wrong photo"
      sign_in
      get "/admin/reports"
      expect(body.map { |report| report.values_at("item_id", "reason", "note") }).to eq([[1, "spam", ""], [2, "other", "Wrong photo"]])
    end

    it "runs RequireAdmin first: 401 anonymous, 403 for customers, and needs the admin scope" do
      get "/admin/reports"
      expect(status).to eq(401)
      as_bob
      get "/admin/reports"
      expect(status).to eq(403)
      header "X-API-Key", nil
      use_token(token_for("ann@example.com", scope: "items"))
      get "/admin/reports"
      expect([status, body["message"]]).to eq([401, "The token does not grant: admin"])
    end
  end

  describe "GET /admin/stats" do
    it "counts users, items and kept orders, and the revenue" do
      as_bob
      place_order(lines: [{ item_id: 1, quantity: 2 }])
      place_order
      post "/orders/2/cancel"
      header "X-API-Key", nil
      sign_in
      get "/admin/stats"
      expect(body).to eq("users" => 2, "items" => 2, "orders" => 1, "revenue" => 49.0)
    end

    it "is served, but not in OpenAPI" do
      expect(Shop.application.openapi["paths"]).not_to have_key("/admin/stats")
    end
  end
end
