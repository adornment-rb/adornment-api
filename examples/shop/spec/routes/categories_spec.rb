# frozen_string_literal: true

RSpec.describe Shop::CategoriesEndpoint do
  let(:garden) do
    { name: "Garden", slug: "garden", children: [{ name: "Tools", slug: "tools", children: [{ name: "Saws", slug: "saws" }] }] }
  end

  describe "GET /categories" do
    it "lists every category by name, with where each belongs" do
      get "/categories"
      expect(body).to eq([{ "id" => 2, "name" => "Furniture", "slug" => "furniture", "parent_id" => nil },
                          { "id" => 1, "name" => "Lighting", "slug" => "lighting", "parent_id" => nil }])
    end
  end

  describe "GET /categories/tree" do
    it "nests subcategories under their parents, at any depth" do
      sign_in
      post_json "/categories", garden
      get "/categories/tree"
      expect(body.map { |root| root["name"] }).to eq(%w[Furniture Garden Lighting])
      expect(body[1].dig("children", 0, "children", 0)).to eq("id" => 5, "name" => "Saws", "slug" => "saws", "children" => [])
    end
  end

  describe "GET /categories/{id}" do
    it "shows a category" do
      get "/categories/1"
      expect(body).to eq("id" => 1, "name" => "Lighting", "slug" => "lighting", "parent_id" => nil)
    end

    it "answers 404 naming the resource" do
      get "/categories/9"
      expect([status, body]).to eq([404, { "code" => "not_found", "message" => "Category 9 not found", "resource" => "category" }])
    end
  end

  describe "POST /categories" do
    it "creates a category with its subcategories: 201 and Location" do
      sign_in
      post_json "/categories", garden
      expect([status, last_response.headers["location"], body["children"][0]["children"][0]["name"]]).to eq([201, "/categories/3", "Saws"])
      get "/categories/5"
      expect(body["parent_id"]).to eq(4)
    end

    it "creates all or none: a taken slug anywhere in the tree is a 409" do
      sign_in
      post_json "/categories", { name: "Lamps", slug: "lamps", children: [{ name: "L", slug: "lighting" }] }
      expect([status, body["code"], store.categories.size]).to eq([409, "taken", 2])
    end

    it "locates a failure deep in the tree" do
      sign_in
      post_json "/categories", { name: "A", slug: "a", children: [{ name: "B", slug: "b", children: [{ name: "C", slug: "Not A Slug" }] }] }
      expect(errors).to eq([["string_pattern_mismatch", ["body", "children", 0, "children", 0, "slug"]]])
    end

    it "is for admins only: 401 anonymous, 403 for customers" do
      post_json "/categories", { name: "X", slug: "x" }
      expect(status).to eq(401)
      as_bob
      post_json "/categories", { name: "X", slug: "x" }
      expect([status, body]).to eq([403, { "code" => "forbidden", "message" => "Admins only" }])
    end
  end
end
