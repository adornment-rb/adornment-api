# frozen_string_literal: true

# `include` and `fields`: from the request's query (`selection: true`), from the action
# (`JSONAPI::Response`), and what neither may name.
module JSONAPISelectionSpec
  class Person
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "people"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String
    attr_reader :city
  end

  class Article
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title

    Field Person
    attr_reader :author
  end
end

RSpec.describe "JSON:API include and fields" do
  article = { id: 1, title: "Ruby", author: { id: 9, name: "Ada", city: "Paris" } }

  # The document of the article, or of a list of it, with these options.
  def document(data, **options)
    Adornment::API::JSONAPI.serialize(data, model: JSONAPISelectionSpec::Article, collection: data.is_a?(Array), **options)
  end

  def refused(article, **options)
    document(article, **options)
    raise "expected InvalidSelection"
  rescue Adornment::API::JSONAPI::InvalidSelection => e
    e.message
  end

  describe "from the action" do
    it "takes include as a String or an Array of paths, and skips blank ones" do
      ["author", ["author"], [:author], " author ,, "].each do |include|
        expect(document(article, include: include)[:included].map { |each| each[:id] }).to eq(["9"])
      end
      expect(document(article, include: "")).not_to have_key(:included)
    end

    it "takes fields per type, as a String or an Array of member names" do
      [{ "articles" => "title", "people" => "city" }, { articles: [:title], people: ["city"] }].each do |fields|
        result = document(article, include: "author", fields: fields)
        expect([result[:data].keys, result[:included][0][:attributes]]).to eq([%i[type id attributes], { city: "Paris" }])
      end
    end

    it "refuses values of another kind" do
      expect(refused(article, include: :author)).to eq("include must be a String or an Array of Strings, got :author")
      expect(refused(article, fields: ["title"])).to eq('fields must be a Hash of resource type => member names, got ["title"]')
      expect(refused(article, fields: { "people" => :city })).to eq("fields[people] must be a String or an Array of Strings, got :city")
    end

    it "refuses names the resources do not have" do
      expect(refused(article, include: "author.boss")).to eq('include path "author.boss": people has no relationship "boss"')
      expect(refused(article, fields: { "pets" => "name" })).to eq("fields[pets]: pets is not a resource type of this document")
      expect(refused(article, fields: { "people" => "name,age,size" })).to eq("fields[people]: unknown members age, size")
    end
  end

  it "joins a query parameter sent more than once into one list" do
    app = build(endpoint do
      Get "/article"
      Output R::JSONAPI[JSONAPISelectionSpec::Article], selection: true
      define_method(:show) { article }
    end)
    query = "include=author&include=author&fields[people]=name&fields[people]=city&fields[articles]="
    body = body_of(request(app, :get, "/article?#{query}"))
    expect(body["data"].keys).to eq(%w[type id])
    expect(body["included"].map { |each| each["attributes"] }).to eq([{ "name" => "Ada", "city" => "Paris" }])
  end
end
