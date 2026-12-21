# frozen_string_literal: true

require "time"

RSpec.describe Shop::ItemsEndpoint do
  def ids = body["items"].map { |item| item["id"] }

  def upload(name, content, type) = Rack::Test::UploadedFile.new(StringIO.new(content), type, original_filename: name)

  describe "GET /items" do
    before do
      as_bob
      post_json "/items", { name: "Floor lamp", price: 10, category_id: 2, tags: ["led"] }
      post_json "/items", { name: "Bookshelf", price: 20, category_id: 1, tags: ["oak"] }
      header "X-API-Key", nil
    end

    it "lists the newest first, with the page's meta" do
      get "/items"
      expect([ids, body["meta"]]).to eq([[4, 3, 2, 1], { "page" => 1, "per_page" => 20, "total" => 4, "currency" => "USD" }])
    end

    it "filters by text, category and price, and sorts" do
      get "/items", q: "LAMP"
      expect(ids).to eq([3, 1])
      get "/items", category_id: 2, sort: "name"
      expect(ids).to eq([3, 2])
      get "/items", min_price: 15, max_price: 100, sort: "-price"
      expect(ids).to eq([1, 4])
      get "/items", sort: "price"
      expect(ids).to eq([3, 4, 1, 2])
    end

    it "filters by tags: ?tag=a&tag=b finds items with all of them" do
      get "/items?tag=led"
      expect(ids).to eq([3, 1])
      get "/items?tag=led&tag=desk"
      expect(ids).to eq([1])
    end

    it "pages" do
      get "/items", per_page: 3, page: 2
      expect([ids, body["meta"]["total"]]).to eq([[1], 4])
    end

    it "shows prices in the currency of the currency cookie" do
      set_cookie "currency=EUR"
      get "/items", sort: "price"
      expect([body["items"].map { |item| item["price"] }, body["meta"]["currency"]]).to eq([[9.2, 18.4, 22.54, 110.4], "EUR"])
      set_cookie "currency=GBP"
      get "/items"
      expect(errors).to eq([["literal_error", %w[cookie currency]]])
    end

    it "echoes X-Request-ID, or generates one" do
      header "X-Request-ID", "req-7"
      get "/items"
      expect(last_response.headers["x-request-id"]).to eq("req-7")
      header "X-Request-ID", nil
      get "/items"
      expect(last_response.headers["x-request-id"]).to match(/\A\h{8}-\h{4}-/)
    end

    it "rejects unknown filters and out-of-range paging, all in one 422" do
      get "/items?colour=red&sort=cheapest&per_page=500&page=0&tag=a&tag=b&tag=c&tag=d&tag=e&tag=f"
      expect(errors).to contain_exactly(
        ["extra_forbidden", %w[query colour]], ["literal_error", %w[query sort]], ["too_long", %w[query tag]],
        ["less_than_equal", %w[query per_page]], ["greater_than_equal", %w[query page]]
      )
    end
  end

  describe "GET /items/export.csv" do
    it "exports the catalogue as CSV" do
      get "/items/export.csv"
      expect([status, last_response.content_type, last_response.body])
        .to eq([200, "text/csv", "id,name,price,stock\n1,Desk lamp,24.5,3\n2,Oak chair,120.0,1\n"])
    end
  end

  describe "GET /items/{id}" do
    it "shows an item, its time as ISO 8601" do
      get "/items/1"
      expect(body.except("created_at")).to eq("id" => 1, "name" => "Desk lamp", "price" => 24.5, "stock" => 3, "tags" => %w[desk led],
                                              "category_id" => 1, "owner_id" => 1, "image" => nil)
      expect(Time.iso8601(body["created_at"])).to eq(Time.utc(2026, 1, 1))
    end

    it "answers 304 without a body while the client's ETag is current" do
      get "/items/1"
      etag = last_response.headers["etag"]
      header "If-None-Match", %("other", #{etag})
      get "/items/1"
      expect([status, last_response.body, last_response.headers["etag"]]).to eq([304, "", etag])
      header "If-None-Match", nil
      sign_in
      patch_json "/items/1", { price: 20 }
      header "If-None-Match", etag
      get "/items/1"
      expect([status, body["price"]]).to eq([200, 20.0])
    end

    it "answers 404 and 422 for missing and invalid ids" do
      get "/items/9"
      expect(body).to eq("code" => "not_found", "message" => "Item 9 not found", "resource" => "item")
      get "/items/lamp"
      expect(errors).to eq([["int_parsing", %w[path id]]])
      get "/items/0"
      expect(errors).to eq([["greater_than_equal", %w[path id]]])
    end

    it "answers 500, never a half-checked body, when a record does not fit its response" do
      store.items[1].name = nil
      errors = StringIO.new
      get "/items/1", {}, "rack.errors" => errors
      expect(status).to eq(500)
      expect(errors.string).to include("ItemsEndpoint#show", "name Input should be a valid string")
    end
  end

  describe "GET /items/{id}/permalink" do
    it "redirects permanently to the item" do
      get "/items/1/permalink"
      expect([status, last_response.headers["location"]]).to eq([301, "/items/1"])
    end
  end

  describe "POST /items" do
    it "sells an item: 201 and Location, owned by the seller" do
      as_bob
      post_json "/items", { name: "Rug", price: 80, stock: 2, tags: ["wool"], category_id: 2 }
      expect([status, last_response.headers["location"]]).to eq([201, "/items/3"])
      expect(body.slice("id", "name", "price", "stock", "tags", "category_id", "owner_id"))
        .to eq("id" => 3, "name" => "Rug", "price" => 80.0, "stock" => 2, "tags" => ["wool"], "category_id" => 2, "owner_id" => 2)
    end

    it "answers 404 for an unknown category and 409 for a taken name" do
      as_bob
      post_json "/items", { name: "Vase", price: 5, category_id: 9 }
      expect([status, body["resource"]]).to eq([404, "category"])
      post_json "/items", { name: "desk LAMP", price: 5 }
      expect([status, body["code"]]).to eq([409, "taken"])
    end

    it "collects every invalid field in one 422" do
      as_bob
      post_json "/items", { price: "cheap", stock: -1, tags: ["x" * 31], colour: "red" }
      expect(errors).to contain_exactly(
        ["missing", %w[body name]], ["float_parsing", %w[body price]], ["greater_than_equal", %w[body stock]],
        ["string_too_long", ["body", "tags", 0]], ["extra_forbidden", %w[body colour]]
      )
    end

    it "needs a user, and a token with the items scope" do
      post_json "/items", { name: "Rug", price: 1 }
      expect(status).to eq(401)
      use_token(token_for(scope: "orders"))
      post_json "/items", { name: "Rug", price: 1 }
      expect([status, last_response.headers["www-authenticate"]]).to eq([401, 'Bearer scope="items"'])
      use_token(token_for(scope: "items"))
      post_json "/items", { name: "Rug", price: 1 }
      expect(status).to eq(201)
    end
  end

  describe "PATCH /items/{id}" do
    before do
      as_bob
      post_json "/items", { name: "Rug", price: 80 }
    end

    it "changes only the fields sent" do
      patch_json "/items/3", { price: 70 }
      expect(body.slice("name", "price")).to eq("name" => "Rug", "price" => 70.0)
    end

    it "lets the owner or an admin change it; 403 for others" do
      patch_json "/items/1", { price: 1 }
      expect([status, body["message"]]).to eq([403, "Only the owner or an admin may change item 1"])
      expect(store.items[1].price).to eq(24.5)
      header "X-API-Key", nil
      sign_in
      patch_json "/items/3", { stock: 5 }
      expect(body["stock"]).to eq(5)
    end

    it "answers 404, 409 and 422" do
      patch_json "/items/9", { price: 1 }
      expect(status).to eq(404)
      patch_json "/items/3", { name: "Oak Chair" }
      expect(status).to eq(409)
      patch_json "/items/3", { category_id: 9 }
      expect([status, body["resource"]]).to eq([404, "category"])
      patch_json "/items/3", { price: -1 }
      expect(errors).to eq([["greater_than", %w[body price]]])
    end

    it "answers 401 before validating the action's own parameters" do
      header "X-API-Key", nil
      patch_json "/items/abc", { name: "x" }
      expect(status).to eq(401)
    end
  end

  describe "DELETE /items/{id}" do
    it "removes an item for the owner or an admin (204); 403 for others" do
      as_bob
      delete "/items/2"
      expect(status).to eq(403)
      header "X-API-Key", nil
      sign_in
      delete "/items/2"
      expect([status, last_response.body]).to eq([204, ""])
      get "/items/2"
      expect(status).to eq(404)
    end
  end

  describe "PUT /items/{id}/image" do
    it "takes a PNG, JPEG or WebP image from the owner, with alt text" do
      sign_in
      put "/items/1/image", image: upload("lamp.png", "PNG", "image/png"), alt: "A lamp"
      expect(body).to eq("filename" => "lamp.png", "content_type" => "image/png", "size" => 3, "alt" => "A lamp")
      get "/items/1"
      expect(body["image"]).to include("filename" => "lamp.png")
    end

    it "answers 415 for another type, 422 without a file" do
      sign_in
      put "/items/1/image", image: upload("notes.txt", "hi", "text/plain")
      expect([status, body]).to eq([415, { "code" => "unsupported_image", "message" => "Unsupported Media Type", "content_type" => "text/plain" }])
      put "/items/1/image", alt: "nothing"
      expect(errors).to eq([["missing", %w[body image]]])
    end

    it "is for the owner or an admin" do
      put "/items/1/image", image: upload("x.png", "X", "image/png")
      expect(status).to eq(401)
      as_bob
      put "/items/1/image", image: upload("x.png", "X", "image/png")
      expect(status).to eq(403)
    end
  end
end
