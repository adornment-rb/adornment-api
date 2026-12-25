# frozen_string_literal: true

RSpec.describe Shop::OrdersEndpoint do
  describe "POST /orders/quote" do
    it "prices a cart without placing it; the body is {\"items\": [...]}" do
      post_json "/orders/quote", { items: [{ item_id: 1, quantity: 2 }, { item_id: 2 }] }
      expect(body).to eq("lines" => [{ "item_id" => 1, "name" => "Desk lamp", "unit_price" => 24.5, "quantity" => 2 },
                                     { "item_id" => 2, "name" => "Oak chair", "unit_price" => 120.0, "quantity" => 1 }],
                         "total" => 169.0)
      expect(store.items[1].stock).to eq(3)
    end

    it "checks the list and its lines" do
      post_json "/orders/quote", { items: [] }
      expect(errors).to eq([["too_short", %w[body items]]])
      post_json "/orders/quote", { items: [{ item_id: 1, quantity: 11 }] }
      expect(errors).to eq([["less_than_equal", ["body", "items", 0, "quantity"]]])
      post_json "/orders/quote", { items: [{ item_id: 9 }] }
      expect([status, body["message"]]).to eq([404, "Item 9 not found"])
    end
  end

  describe "POST /orders" do
    before { as_bob }

    it "places an order: 201 and Location, the prices as they were, the stock taken" do
      place_order(lines: [{ item_id: 1, quantity: 2 }, { item_id: 2 }])
      expect([status, last_response.headers["location"]]).to eq([201, "/orders/1"])
      expect(body.except("created_at")).to eq(
        "id" => 1, "status" => "paid", "total" => 169.0,
        "lines" => [{ "item_id" => 1, "name" => "Desk lamp", "unit_price" => 24.5, "quantity" => 2 },
                    { "item_id" => 2, "name" => "Oak chair", "unit_price" => 120.0, "quantity" => 1 }],
        "shipping_address" => ShopHelpers::ADDRESS_JSON, "billing_address" => ShopHelpers::ADDRESS_JSON
      )
      expect([store.items[1].stock, store.items[2].stock]).to eq([1, 0])
    end

    it "keeps a billing address of its own" do
      place_order(billing_address: ShopHelpers::ADDRESS.merge(city: "Lviv"))
      expect(body["billing_address"]["city"]).to eq("Lviv")
    end

    it "locates every failure in the nested order in one 422" do
      place_order(lines: [{ item_id: 1, quantity: 0 }, { item_id: 2, colour: "red" }], payment_method_id: "card", billing_address: { city: "" })
      expect(errors).to contain_exactly(
        ["greater_than_equal", ["body", "lines", 0, "quantity"]], ["extra_forbidden", ["body", "lines", 1, "colour"]],
        ["missing", %w[body billing_address line1]], ["string_too_short", %w[body billing_address city]],
        ["missing", %w[body billing_address zip]], ["string_pattern_mismatch", %w[body payment_method_id]]
      )
    end

    it "answers 409 with what is left when a line is out of stock, and takes nothing" do
      place_order(lines: [{ item_id: 1 }, { item_id: 2, quantity: 2 }])
      expect([status, body]).to eq([409, { "code" => "out_of_stock", "message" => "Only 1 left of item 2", "item_id" => 2, "available" => 1 }])
      expect([store.items[1].stock, store.orders]).to eq([3, {}])
    end

    it "answers 402 when the card is declined" do
      place_order(payment_method_id: "pm_card_declined")
      expect([status, body]).to eq([402, { "code" => "payment_declined", "message" => "The card was declined (24.50 not charged)" }])
    end

    it "answers 503 with Retry-After when the payment provider fails" do
      place_order(payment_method_id: "pm_card_processing_error")
      expect([status, last_response.headers["retry-after"], body["code"]]).to eq([503, "30", "service_unavailable"])
      expect(store.items[1].stock).to eq(3)
    end

    it "answers 404 for an unknown item" do
      place_order(lines: [{ item_id: 9 }])
      expect(status).to eq(404)
    end

    it "needs a user, and a token with the orders scope" do
      header "X-API-Key", nil
      place_order
      expect(status).to eq(401)
      use_token(token_for(scope: "items"))
      place_order
      expect([status, body["message"]]).to eq([401, "The token does not grant: orders"])
    end
  end

  describe "GET /orders" do
    it "lists the caller's own orders, newest first" do
      as_bob
      2.times { place_order }
      header "X-API-Key", nil
      sign_in
      place_order
      get "/orders"
      expect(body.map { |order| order["id"] }).to eq([3])
      header "X-API-Key", "key-bob"
      get "/orders"
      expect(body.map { |order| order["id"] }).to eq([2, 1])
    end
  end

  describe "GET /orders/{id}" do
    it "shows one of the caller's orders; another's is not found" do
      sign_in
      place_order
      get "/orders/1"
      expect(body["id"]).to eq(1)
      as_bob
      get "/orders/1"
      expect([status, body["message"]]).to eq([404, "Order 1 not found"])
    end
  end

  describe "POST /orders/{id}/cancel" do
    before do
      as_bob
      place_order(lines: [{ item_id: 1, quantity: 3 }])
    end

    it "cancels a paid order and puts the stock back" do
      post "/orders/1/cancel"
      expect([body["status"], store.items[1].stock]).to eq(["cancelled", 3])
    end

    it "answers 409 for an order already cancelled" do
      post "/orders/1/cancel"
      post "/orders/1/cancel"
      expect(status).to eq(409)
      expect(body).to eq("code" => "not_cancellable", "message" => "A cancelled order cannot be cancelled", "order_status" => "cancelled")
    end

    it "answers 404 for another's order" do
      header "X-API-Key", nil
      sign_in
      post "/orders/1/cancel"
      expect(status).to eq(404)
    end
  end
end
