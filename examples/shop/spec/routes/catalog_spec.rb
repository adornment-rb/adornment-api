# frozen_string_literal: true

RSpec.describe Shop::CatalogEndpoint do
  let(:jsonapi) { "application/vnd.api+json" }

  # category_id: :null sends null linkage ("category": {"data": null}). relationships: more of
  # them, as sent (brand: { data: { type: "brands", id: "1" } }).
  def document(attributes, id: nil, category_id: nil, relationships: {}, included: nil)
    data = { type: "items", attributes: attributes }
    data[:id] = id if id
    links = relationships.dup
    links[:category] = { data: category_id == :null ? nil : { type: "categories", id: category_id } } if category_id
    data[:relationships] = links unless links.empty?
    JSON.generate({ data: data, included: included }.compact)
  end

  # The attributes an item created with only these has.
  def defaults(**attributes)
    { "name" => nil, "price" => nil, "stock" => 0, "tags" => [], "description" => nil, "condition" => "new", "sku" => nil,
      "dimensions" => nil, "available-from" => nil }.merge(attributes.transform_keys(&:to_s))
  end

  # The seeded desk lamp, as the catalogue shows it.
  def lamp
    { "name" => "Desk lamp", "price" => 24.5, "stock" => 3, "tags" => %w[desk led], "description" => "A dimmable LED lamp.",
      "condition" => "new", "sku" => "LMN-DESK-1",
      "dimensions" => { "width-cm" => 15.0, "height-cm" => 45.0, "depth-cm" => 15.0, "weight-g" => 900 }, "available-from" => nil }
  end

  def identifiers(resources) = resources.map { |resource| resource.values_at("type", "id") }

  def review(item_id, rating, text)
    post_json "/items/#{item_id}/reviews", { review: { rating: rating, text: text } }
  end

  # Garden (3) > Tools (4); bob sells a saw (3) in Tools; reviews of the lamp by bob (1) and ann (2).
  def seed_tree_and_reviews
    sign_in
    post_json "/categories", { name: "Garden", slug: "garden", children: [{ name: "Tools", slug: "tools" }] }
    review(1, 5, "Bright")
    header "X-API-Key", "key-bob"
    review(1, 4, "Fine")
    post "/catalog/items", document({ name: "Saw", price: 15 }, category_id: "4"), "CONTENT_TYPE" => jsonapi
    header "X-API-Key", nil
  end

  describe "GET /catalog/items" do
    it "answers a JSON:API document, a page of items with the page in its meta, and no links" do
      get "/catalog/items"
      expect(last_response.content_type).to eq(jsonapi)
      expect(body["data"].map { |item| [item["type"], item["id"], item.key?("links")] }).to eq([["items", "1", false], ["items", "2", false]])
      expect(body.slice("links", "meta")).to eq("meta" => { "page" => 1, "per-page" => 20, "total" => 2, "pages" => 1 })
      get "/catalog/items?page[number]=2&page[size]=1"
      expect([body["data"].map { |item| item["id"] }, body["meta"]]).to eq([["2"], { "page" => 2, "per-page" => 1, "total" => 2, "pages" => 2 }])
      get "/catalog/items?page[size]=101"
      expect(errors).to eq([["less_than_equal", %w[query page[size]]]])
    end

    it "loads reviews only when included; their count and average are each item's meta either way" do
      seed_tree_and_reviews
      get "/catalog/items"
      expect(body["data"][0]["meta"]).to eq("review-count" => 2, "average-rating" => 4.5)
      expect(body["data"][0]["relationships"]).not_to have_key("reviews") # not loaded: no relationship object
      get "/catalog/items?include=reviews.author"
      expect(identifiers(body["data"][0]["relationships"]["reviews"]["data"])).to eq([%w[reviews 2], %w[reviews 1]])
      expect([body["data"][2]["relationships"]["reviews"], body["data"][2]["meta"]])
        .to eq([{ "data" => [] }, { "review-count" => 0, "average-rating" => nil }])
      expect(identifiers(body["included"])).to eq([%w[reviews 2], %w[users 2], %w[reviews 1], %w[users 1]])
    end
  end

  describe "GET /catalog/items/{id}" do
    it "relates an item to its category, brand, seller, accessories and reviews" do
      seed_tree_and_reviews
      get "/catalog/items/1"
      expect(body["data"]["attributes"]).to eq(lamp)
      relationships = body["data"]["relationships"]
      expect(relationships.transform_values { |relationship| relationship["data"] }).to eq(
        "category" => { "type" => "categories", "id" => "1" }, "brand" => { "type" => "brands", "id" => "1" },
        "seller" => { "type" => "users", "id" => "1" }, "accessories" => [], "variants" => [],
        "reviews" => [{ "type" => "reviews", "id" => "2" }, { "type" => "reviews", "id" => "1" }]
      )
      expect(relationships["reviews"].keys).to eq(["data"]) # relationships carry no meta
      expect(body["data"]["meta"]).to eq("review-count" => 2, "average-rating" => 4.5)
      expect(body).not_to have_key("included")
    end

    it "includes related resources with their attributes and relationships, each once" do
      seed_tree_and_reviews
      get "/catalog/items/1?include=category,seller,reviews.author"
      reviews = body["included"].select { |resource| resource["type"] == "reviews" }
      expect(reviews.map { |each| [each["attributes"].except("created-at"), each.dig("relationships", "author", "data", "id")] })
        .to eq([[{ "rating" => 4, "text" => "Fine" }, "2"], [{ "rating" => 5, "text" => "Bright" }, "1"]])
      expect(Time.iso8601(reviews[0]["attributes"]["created-at"])).to be_within(60).of(Time.now)
      # ann is the seller and an author: one users:1
      expect(identifiers(body["included"])).to eq([%w[categories 1], %w[users 1], %w[reviews 2], %w[users 2], %w[reviews 1]])
      expect(body["included"][0]).to eq("type" => "categories", "id" => "1", "attributes" => { "name" => "Lighting", "slug" => "lighting" },
                                        "relationships" => { "parent" => { "data" => nil } })
    end

    it "includes accessories, items themselves, one level deep" do
      get "/catalog/items/2?include=brand,accessories.brand"
      expect(body.dig("data", "attributes")).to include("condition" => "used", "dimensions" => nil)
      expect(body.dig("data", "relationships", "accessories", "data")).to eq([{ "type" => "items", "id" => "1" }])
      expect(identifiers(body["included"])).to eq([%w[brands 2], %w[items 1], %w[brands 1]])
      accessory = body["included"][1]
      expect(accessory["attributes"]).to eq(lamp)
      expect(accessory["relationships"]).not_to have_key("accessories") # not loaded: no linkage, no member
      expect(body["included"][0]["attributes"]).to eq("name" => "Nordic Oak", "country" => "SE")
    end

    it "follows a relationship to the same type: a category's parents" do
      seed_tree_and_reviews
      get "/catalog/items/3?include=category.parent"
      expect(body["included"].map { |category| [category["id"], category["attributes"]["name"], category.dig("relationships", "parent", "data")] })
        .to eq([["4", "Tools", { "type" => "categories", "id" => "3" }], ["3", "Garden", nil]])
    end

    it "answers sparse fieldsets, attributes and relationships alike" do
      get "/catalog/items/1?fields[items]=name,seller&include=seller&fields[users]=name"
      expect(body["data"].slice("attributes", "relationships"))
        .to eq("attributes" => { "name" => "Desk lamp" }, "relationships" => { "seller" => { "data" => { "type" => "users", "id" => "1" } } })
      expect(body["included"]).to eq([{ "type" => "users", "id" => "1", "attributes" => { "name" => "Ann" } }])
    end

    it "answers 400 for an include or field the resources do not have, and 404 for a missing item" do
      get "/catalog/items/1?include=owner"
      expect(status).to eq(400)
      get "/catalog/items/1?include=reviews.item"
      expect(status).to eq(400)
      get "/catalog/items/9"
      expect(status).to eq(404)
    end
  end

  describe "GET /catalog/brands" do
    it "lists the brands an item may link to" do
      get "/catalog/brands"
      expect(body["data"]).to eq([{ "type" => "brands", "id" => "1", "attributes" => { "name" => "Lumen", "country" => "DE" } },
                                  { "type" => "brands", "id" => "2", "attributes" => { "name" => "Nordic Oak", "country" => "SE" } }])
      expect(body).not_to have_key("meta") # none declared
    end
  end

  describe "POST /catalog/items" do
    before { as_bob }

    let(:full) do
      { name: "Vase", price: 9.5, stock: 2, tags: ["glass"], description: "Hand-blown.", condition: "refurbished", sku: "VASE-01",
        dimensions: { "width-cm": 12, "height-cm": 30, "depth-cm": 12, "weight-g": 800 }, "available-from": "2027-03-01" }
    end
    let(:links) do
      { brand: { data: { type: "brands", id: "2" } },
        accessories: { data: [{ type: "items", id: "1" }, { type: "items", id: "2" }, { type: "items", id: "1" }] } }
    end

    it "creates an item from a JSON:API request document, its category a relationship" do
      post "/catalog/items", document({ name: "Vase", price: 9.5, tags: ["glass"] }, category_id: "1"), "CONTENT_TYPE" => jsonapi
      expect([status, last_response.headers["location"]]).to eq([201, "/catalog/items/3"])
      expect(body["data"]).to include("type" => "items", "id" => "3", "attributes" => defaults(name: "Vase", price: 9.5, tags: ["glass"]))
      expect(body.dig("data", "relationships", "seller", "data")).to eq("type" => "users", "id" => "2")
      expect(body.dig("data", "relationships", "category", "data")).to eq("type" => "categories", "id" => "1")
      expect(body.dig("data", "relationships").values_at("brand", "accessories")).to eq([{ "data" => nil }, { "data" => [] }])
    end

    it "reads every attribute, the object one included, and to-one and to-many relationships" do
      post "/catalog/items", document(full, category_id: "2", relationships: links), "CONTENT_TYPE" => jsonapi
      expect(status).to eq(201)
      dimensions = { "width-cm" => 12.0, "height-cm" => 30.0, "depth-cm" => 12.0, "weight-g" => 800 }
      expect(body.dig("data", "attributes")).to eq(defaults(**full, price: 9.5, dimensions: dimensions))
      relationships = body.dig("data", "relationships").transform_values { |relationship| relationship["data"] }
      items = [{ "type" => "items", "id" => "1" }, { "type" => "items", "id" => "2" }] # each once, in order
      expect(relationships.slice("brand", "accessories")).to eq("brand" => { "type" => "brands", "id" => "2" }, "accessories" => items)
      record = store.items[3]
      expect([record.brand_id, record.accessory_ids, record.available_from, record.dimensions.weight_g]).to eq([2, [1, 2], Date.new(2027, 3, 1), 800])
    end

    it "answers with include and fields, as GET does" do
      post "/catalog/items?include=brand&fields[items]=name,brand&fields[brands]=name", document(full, relationships: links),
           "CONTENT_TYPE" => jsonapi
      expect(body["data"].slice("attributes", "relationships"))
        .to eq("attributes" => { "name" => "Vase" }, "relationships" => { "brand" => { "data" => { "type" => "brands", "id" => "2" } } })
      expect(body["included"]).to eq([{ "type" => "brands", "id" => "2", "attributes" => { "name" => "Nordic Oak" } }])
    end

    it "creates the item once for a repeated Idempotency-Key, per user" do
      header "Idempotency-Key", "order-7f3a9c"
      2.times { post "/catalog/items", document(full), "CONTENT_TYPE" => jsonapi }
      expect([status, last_response.headers["location"], store.items.size]).to eq([201, "/catalog/items/3", 3])
      header "X-API-Key", nil
      sign_in
      post "/catalog/items", document(full.merge(name: "Ann's vase", sku: "VASE-02")), "CONTENT_TYPE" => jsonapi
      expect([status, body.dig("data", "id")]).to eq([201, "4"])
      header "Idempotency-Key", "short"
      post "/catalog/items", document(full), "CONTENT_TYPE" => jsonapi
      expect(errors).to eq([["string_too_short", %w[header Idempotency-Key]]])
    end

    it "locates failures in the document" do
      post "/catalog/items", document({ name: "Vase", price: 0, tags: ["x" * 31] }), "CONTENT_TYPE" => jsonapi
      expect(errors).to contain_exactly(["greater_than", %w[body data attributes price]],
                                        ["string_too_long", ["body", "data", "attributes", "tags", 0]])
      post "/catalog/items", JSON.generate(data: { type: "products", attributes: { name: "Vase", price: 1 } }), "CONTENT_TYPE" => jsonapi
      expect(errors).to eq([["literal_error", %w[body data type]]])
    end

    it "locates failures in the attributes, the object one included, and in the linkage" do
      post "/catalog/items", document(full.merge(condition: "broken", sku: "vase", "available-from": "soon",
                                                 dimensions: { "width-cm": 0, "height-cm": 1, "depth-cm": 1, "weight-g": 1, colour: "red" })),
           "CONTENT_TYPE" => jsonapi
      expect(errors).to contain_exactly(["literal_error", %w[body data attributes condition]],
                                        ["string_pattern_mismatch", %w[body data attributes sku]],
                                        ["date_parsing", %w[body data attributes available-from]],
                                        ["greater_than", %w[body data attributes dimensions width-cm]],
                                        ["extra_forbidden", %w[body data attributes dimensions colour]])
      # A document that is wrong as a document is answered before its values are checked.
      mixed = { accessories: { data: [{ type: "items", id: "1" }, { type: "brands", id: "1" }] } }
      post "/catalog/items", document(full.merge(price: 0), relationships: mixed), "CONTENT_TYPE" => jsonapi
      expect(errors).to eq([["literal_error", ["body", "data", "relationships", "accessories", "data", 1, "type"]]])
    end

    describe "variants, new resources sent whole in included" do
      let(:links) { { variants: { data: %w[red-m blue-l red-m].map { |id| { type: "variants", id: id } } } } } # red-m twice
      let(:included) do
        [{ type: "variants", id: "red-m", attributes: { color: "Red", size: "M", stock: 2 } },
         { type: "variants", id: "blue-l", attributes: { color: "Blue", size: "L", price: 11 } }]
      end

      it "creates them with the item, each once, under ids of the shop's" do
        post "/catalog/items?include=variants", document({ name: "Scarf", price: 9.5 }, relationships: links, included: included),
             "CONTENT_TYPE" => jsonapi
        expect(status).to eq(201)
        expect(body.dig("data", "relationships", "variants", "data")).to eq(%w[1 2].map { |id| { "type" => "variants", "id" => id } })
        expect(body["included"].map { |variant| variant["attributes"] }).to eq( # a variant without a price sells at the item's
          [{ "color" => "Red", "size" => "M", "stock" => 2, "price" => 9.5 }, { "color" => "Blue", "size" => "L", "stock" => 0, "price" => 11.0 }]
        )
        expect(store.variants.values.map { |variant| [variant.item_id, variant.color] }).to eq([[3, "Red"], [3, "Blue"]])
      end

      it "locates their failures in included, and needs each one there" do
        bad = [included[0].merge(attributes: { color: "Red", size: "XXL", stock: -1 }), included[1]]
        post "/catalog/items", document({ name: "Scarf", price: 9.5 }, relationships: links, included: bad), "CONTENT_TYPE" => jsonapi
        expect(errors).to contain_exactly(["literal_error", ["body", "included", 0, "attributes", "size"]],
                                          ["greater_than_equal", ["body", "included", 0, "attributes", "stock"]])
        post "/catalog/items", document({ name: "Scarf", price: 9.5 }, relationships: links), "CONTENT_TYPE" => jsonapi
        # Not included: only the link is there, so what the variant lacks is located at the link.
        expect(errors).to eq((0..2).map { |index| ["missing", ["body", "data", "relationships", "variants", "data", index, "attributes", "color"]] })
      end

      it "refuses two of one colour and size" do
        twin = included + [{ type: "variants", id: "red-m-2", attributes: { color: "red", size: "M" } }]
        twins = { variants: { data: [{ type: "variants", id: "red-m" }, { type: "variants", id: "red-m-2" }] } }
        post "/catalog/items", document({ name: "Scarf", price: 9.5 }, relationships: twins, included: twin), "CONTENT_TYPE" => jsonapi
        expect([status, body["message"]]).to eq([422, "Variant red/M is listed twice"])
      end

      it "documents only what the document carries: linkage is type and id, included holds the variants" do
        schemas = Shop.application.openapi.dig("components", "schemas")
        request = schemas.values.find { |schema| schema["title"] == "CatalogItemRequestRequestDocument" }
        expect(request.dig("properties", "included", "items", "$ref")).to end_with("VariantRequestRequestResource")
        brand = request.dig("properties", "data", "properties", "relationships", "properties", "brand", "properties", "data", "anyOf", 0)
        expect(brand["properties"].keys).to eq(%w[type id])
      end
    end

    it "answers 404 for an unknown category, brand or accessory, and 409 for a taken SKU" do
      post "/catalog/items", document({ name: "Vase", price: 1 }, category_id: "9"), "CONTENT_TYPE" => jsonapi
      expect([status, body["resource"]]).to eq([404, "category"])
      post "/catalog/items", document({ name: "Vase", price: 1 }, relationships: { brand: { data: { type: "brands", id: "9" } } }),
           "CONTENT_TYPE" => jsonapi
      expect([status, body["message"]]).to eq([404, "Brand 9 not found"])
      post "/catalog/items", document({ name: "Vase", price: 1 }, relationships: { accessories: { data: [{ type: "items", id: "9" }] } }),
           "CONTENT_TYPE" => jsonapi
      expect([status, body["message"]]).to eq([404, "Item 9 not found"])
      post "/catalog/items", document({ name: "Vase", price: 1, sku: "LMN-DESK-1" }), "CONTENT_TYPE" => jsonapi
      expect([status, body["value"]]).to eq([409, "LMN-DESK-1"])
    end

    it "needs a signed-in user" do
      header "X-API-Key", nil
      post "/catalog/items", document({ name: "Vase", price: 1 }), "CONTENT_TYPE" => jsonapi
      expect(status).to eq(401)
    end
  end

  describe "PUT /catalog/items/{id}" do
    before do
      as_bob
      post "/catalog/items", document({ name: "Vase", price: 9.5, stock: 4, tags: ["glass"] }, category_id: "1"), "CONTENT_TYPE" => jsonapi
    end

    def replace(id, attributes, data_id: id.to_s, category_id: nil)
      put "/catalog/items/#{id}", document(attributes, id: data_id, category_id: category_id), "CONTENT_TYPE" => jsonapi
    end

    it "replaces the whole item: what the document leaves out takes its default" do
      replace(3, { name: "Big vase", price: 12 })
      expect(status).to eq(200)
      expect(body["data"]["attributes"]).to eq(defaults(name: "Big vase", price: 12.0))
      expect(body.dig("data", "relationships", "category")).to eq("data" => nil)
      expect(store.items[3].to_h.slice(:name, :stock, :category_id)).to eq(name: "Big vase", stock: 0, category_id: nil)
    end

    it "sets the category relationship, or clears it with null linkage" do
      replace(3, { name: "Vase", price: 9.5 }, category_id: "2")
      expect(body.dig("data", "relationships", "category", "data")).to eq("type" => "categories", "id" => "2")
      replace(3, { name: "Vase", price: 9.5 }, category_id: :null)
      expect([status, body.dig("data", "relationships", "category")]).to eq([200, { "data" => nil }])
      expect(store.items[3].category_id).to be_nil
    end

    it "answers 409 when data.id is not the item the URL names, pointing at it" do
      replace(3, { name: "X", price: 1 }, data_id: "1")
      expect([status, body]).to eq([409, { "code" => "id_mismatch", "message" => "data.id is 1, the URL names item 3" }])
      json_api = Shop.app(error_renderer: :json_api)
      env = Rack::MockRequest.env_for("/catalog/items/3", method: "PUT", "HTTP_X_API_KEY" => "key-bob", "CONTENT_TYPE" => jsonapi,
                                                          input: document({ name: "X", price: 1 }, id: "1"))
      _, _, chunks = json_api.call(env)
      expect(JSON.parse(chunks.to_enum(:each).to_a.join)["errors"][0]["source"]).to eq("pointer" => "/data/id")
    end

    it "sets the brand and accessories, and refuses the item as its own accessory, pointing at the link" do
      put "/catalog/items/3", document({ name: "Vase", price: 9.5 }, id: "3", relationships: {
                                         brand: { data: { type: "brands", id: "1" } }, accessories: { data: [{ type: "items", id: "1" }] }
                                       }), "CONTENT_TYPE" => jsonapi
      expect(store.items[3].to_h.slice(:brand_id, :accessory_ids)).to eq(brand_id: 1, accessory_ids: [1])
      itself = { accessories: { data: [{ type: "items", id: "1" }, { type: "items", id: "3" }] } }
      own = document({ name: "Vase", price: 9.5 }, id: "3", relationships: itself)
      put "/catalog/items/3", own, "CONTENT_TYPE" => jsonapi
      expect([status, body]).to eq([422, { "code" => "invalid_relationship", "message" => "Item 3 cannot be its own accessory",
                                           "relationship" => "accessories" }])
      json_api = Shop.app(error_renderer: :json_api)
      env = Rack::MockRequest.env_for("/catalog/items/3", method: "PUT", "HTTP_X_API_KEY" => "key-bob", "CONTENT_TYPE" => jsonapi, input: own)
      _, _, chunks = json_api.call(env)
      error = JSON.parse(chunks.to_enum(:each).to_a.join)["errors"][0]
      expect(error).to include("source" => { "pointer" => "/data/relationships/accessories/data/1" }, "meta" => { "relationship" => "accessories" })
    end

    it "replaces the variants, and removes them when the document has none" do
      variants = { variants: { data: [{ type: "variants", id: "a" }] } }
      put "/catalog/items/3", document({ name: "Vase", price: 9.5 }, id: "3", relationships: variants,
                                                                     included: [{ type: "variants", id: "a", attributes: { color: "Clear" } }]),
          "CONTENT_TYPE" => jsonapi
      expect(store.variants.values.map(&:color)).to eq(["Clear"])
      replace(3, { name: "Vase", price: 9.5 })
      expect([body.dig("data", "relationships", "variants", "data"), store.variants]).to eq([[], {}])
    end

    it "requires data.id, as JSON:API does" do
      put "/catalog/items/3", document({ name: "X", price: 1 }), "CONTENT_TYPE" => jsonapi
      expect(errors).to eq([["missing", %w[body data id]]])
    end

    it "answers 409 for a taken name, 404 for a missing item or category" do
      replace(3, { name: "Oak chair", price: 1 })
      expect([status, body["code"]]).to eq([409, "taken"])
      replace(9, { name: "X", price: 1 })
      expect(status).to eq(404)
      replace(3, { name: "X", price: 1 }, category_id: "9")
      expect([status, body["resource"]]).to eq([404, "category"])
    end

    it "is for the owner or an admin" do
      replace(1, { name: "X", price: 1 })
      expect([status, body["message"]]).to eq([403, "Only the owner or an admin may change item 1"])
      header "X-API-Key", nil
      sign_in
      replace(3, { name: "Ann's vase", price: 20 })
      expect(body["data"]["attributes"]["name"]).to eq("Ann's vase")
    end
  end
end
