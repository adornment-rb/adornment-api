# frozen_string_literal: true

# The app as a whole: its documents, its settings, and how a test replaces its parts.
RSpec.describe Shop::ShopApp do
  let(:openapi) { Shop.application.openapi }

  it "serves the docs page and the OpenAPI document" do
    get "/docs"
    expect([status, last_response.content_type]).to eq([200, "text/html; charset=utf-8"])
    get "/openapi.json"
    expect(body.dig("info", "title")).to eq("Shop API")
  end

  it "names operations for client generators (generate_unique_id)" do
    ids = openapi["paths"].values.flat_map(&:values).map { |operation| operation["operationId"] }
    expect(ids).to include("items_index", "orders_create", "users_update_me", "system_show", "kubernetes_show")
    expect(ids.uniq.size).to eq(ids.size)
  end

  it "documents every way to sign in, with the scopes each operation needs" do
    expect(openapi.dig("paths", "/orders", "get", "security"))
      .to contain_exactly({ "APIKeyCookie" => ["orders"] }, { "OAuth2PasswordBearer" => ["orders"] }, { "APIKeyHeader" => ["orders"] })
    expect(openapi.dig("components", "securitySchemes", "OAuth2PasswordBearer", "flows", "password", "scopes").keys).to eq(%w[items orders admin])
    expect(openapi.dig("paths", "/items", "get")).not_to have_key("security")
  end

  it "documents the errors domain exceptions map to, and the app-wide 503" do
    responses = openapi.dig("paths", "/orders", "post", "responses")
    expect(responses.keys).to eq(%w[201 401 402 404 409 422 500 503])
    expect(responses.dig("409", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/Error_out_of_stock")
  end

  it "renders JSON:API error documents with ShopApp[error_renderer: :json_api], pointing at the input" do
    json_api = Shop.app(error_renderer: :json_api)
    env = Rack::MockRequest.env_for("/orders", method: "POST", "HTTP_X_API_KEY" => "key-bob", "CONTENT_TYPE" => "application/json",
                                               input: JSON.generate(lines: [{ item_id: 1 }, { item_id: 2, quantity: 2 }],
                                                                    shipping_address: ShopHelpers::ADDRESS, payment_method_id: "pm_card_visa"))
    _, _, chunks = json_api.call(env)
    expect(JSON.parse(chunks.to_enum(:each).to_a.join)["errors"]).to eq(
      [{ "status" => "409", "code" => "out_of_stock", "title" => "Out of stock", "detail" => "Only 1 left of item 2",
         "source" => { "pointer" => "/lines/1/quantity" }, "meta" => { "item_id" => 2, "available" => 1 } }]
    )
  end

  context "with the payment gateway stubbed in a test app" do
    let(:charged) { [] }
    let(:app) do
      charges = charged
      gateway = Object.new
      gateway.define_singleton_method(:charge!) { |method, amount| charges << [method, amount] }
      Class.new(Shop::ShopApp) { stub Shop::PaymentGateway, gateway }.new
    end

    it "charges the stub, whatever the payment method" do
      as_bob
      place_order(payment_method_id: "pm_card_declined")
      expect([status, charged]).to eq([201, [["pm_card_declined", 24.5]]])
    end
  end
end
