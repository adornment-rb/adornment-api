# frozen_string_literal: true

# A JSON:API document holds one resource object for a type and id. The writer reaches one resource
# along several paths: equal objects are written once, linkage that only one of them loaded is
# merged, and anything else that differs is a conflict.
module JSONAPIIdentitySpec
  class Tag
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "tags"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :label
  end

  class Person
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "people"]

    Field Optional[Integer]
    attr_reader :id

    Field String
    attr_reader :name

    Field Optional[List[Tag]], default: Unset
    attr_reader :tags
  end

  class Article
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title

    Field Optional[Person], default: Unset
    attr_reader :author

    Field Optional[Person], default: Unset
    attr_reader :editor
  end
end

RSpec.describe "JSON:API documents: one object for a resource" do
  json_api = Adornment::API::JSONAPI

  let(:ruby) { { id: 5, label: "ruby" } }
  let(:ann) { { id: 1, name: "Ann" } }

  def article(id = 1, title: "Annotations", **relationships) = { id: id, title: title, **relationships }

  # The document of these articles.
  def document(*articles, **options)
    Adornment::API::JSONAPI.serialize(articles, model: JSONAPIIdentitySpec::Article, collection: true, **options)
  end

  def linkage(type, id) = { data: { type: type, id: id } }

  describe "primary data" do
    it "holds a resource given twice once" do
      expect(document(article, article)[:data]).to eq([{ type: "articles", id: "1", attributes: { title: "Annotations" } }])
    end

    it "takes the relationships that only one of the two loaded" do
      merged = { author: linkage("people", "1"), editor: { data: nil } }
      expect(document(article(author: ann), article(editor: nil))[:data]).to match([include(relationships: merged)])
      expect(document(article, article(author: ann, editor: nil))[:data]).to match([include(relationships: merged)])
    end

    it "is a conflict when an attribute or a relationship differs" do
      twice = [json_api::ConflictError, "primary data holds articles:1 twice"]
      expect { document(article(title: "A"), article(title: "B")) }.to raise_error(*twice)
      expect { document(article(author: ann), article(author: nil)) }.to raise_error(*twice)
    end
  end

  describe "included resources" do
    it "are written once, however many relationships lead to them" do
      included = document(article(author: ann, editor: ann), article(2, author: ann, editor: nil), include: "author,editor")[:included]
      expect(included).to eq([{ type: "people", id: "1", attributes: { name: "Ann" } }])
    end

    it "take the linkage that one of the relationships loaded" do
      included = document(article(author: ann, editor: { **ann, tags: [ruby] }), include: "author,editor")[:included]
      expect(included).to match([include(id: "1", relationships: { tags: { data: [{ type: "tags", id: "5" }] } })])
    end

    it "are followed further, each to its own depth" do
      tagged = { **ann, tags: [ruby] }
      included = document(article(author: tagged, editor: tagged), include: "author,editor.tags")[:included]
      expect(included.map { |resource| resource.values_at(:type, :id) }).to eq([%w[people 1], %w[tags 5]])
    end

    it "are walked once for a resource given twice" do
      expect(document(article(author: ann), article(author: ann), include: "author")[:included].size).to eq(1)
    end

    it "leave out a relationship to nothing" do
      expect(document(article(author: nil), include: "author")).to include(included: [])
    end

    it "cannot come from a relationship that was not loaded" do
      expect { document(article, include: "author") }
        .to raise_error(json_api::MissingIncludedData, "articles:1: relationship author was not loaded (nil) and cannot be included")
      expect { document(article(author: { **ann, tags: nil }), include: "author.tags") }
        .to raise_error(json_api::MissingIncludedData, /\Apeople:1: relationship tags was not loaded/)
    end
  end

  describe "conflicts: :first" do
    let(:ben) { { id: 1, name: "Ben" } } # another name for the person with Ann's id

    it "keeps the first representation of an included resource" do
      included = document(article(author: ann, editor: ben), include: "author,editor", conflicts: :first)[:included]
      expect(included).to eq([{ type: "people", id: "1", attributes: { name: "Ann" } }])
    end

    it "writes primary data as given" do
      titles = document(article(title: "A"), article(title: "B"), conflicts: :first)[:data].map { |resource| resource[:attributes] }
      expect(titles).to eq([{ title: "A" }, { title: "B" }])
    end

    it "is the only other policy there is" do
      expect { document(conflicts: :last) }.to raise_error(ArgumentError, "conflicts must be :raise or :first, got :last")
    end
  end

  it "writes the id of a resource without one as null, as the document says" do
    person = Adornment::API::JSONAPI.serialize({ id: nil, name: "Ann" }, model: JSONAPIIdentitySpec::Person, collection: false)
    expect(person).to eq(data: { type: "people", id: nil, attributes: { name: "Ann" } })
  end
end
