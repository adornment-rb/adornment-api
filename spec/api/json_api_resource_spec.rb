# frozen_string_literal: true

# `include JSONAPI::Resource[type: ...]`: what a resource class may declare. A mistake in the
# brackets raises where it is written; one in the class's fields is found when the app is built.
RSpec.describe "JSON:API resource declarations" do
  resource = Adornment::API::JSONAPI::Resource
  boolean = Adornment::Model::Boolean
  list = Adornment::Model::List
  map = Adornment::Model::Map

  # A resource class named Thing with these fields (name => type, or [type, Field options]).
  def thing(declaration = { type: "things" }, id: Integer, **fields)
    model = stub_const("Thing", Class.new { include Adornment::Model[] })
    model.include(Adornment::API::JSONAPI::Resource[**declaration])
    { id: id, **fields }.each do |name, (type, options)|
      model.Field(type, **options.to_h)
      model.attr_reader(name)
    end
    model
  end

  # The problems of an app that answers with this resource.
  def problems_of(model)
    registry_problems do
      build(endpoint do
        Get "/thing"
        Output R::JSONAPI[model]
        define_method(:show) { nil }
      end)
    end
  end

  describe "the brackets" do
    it "take a member name as the type, a Symbol as the id, and true or false" do
      expect { resource[type: "two words"] }.to raise_error(ArgumentError, 'Resource[type:] must be a JSON:API member name, got "two words"')
      expect { resource[type: "things", id: "uuid"] }.to raise_error(ArgumentError, 'Resource[id:] must be a field name (a Symbol), got "uuid"')
      expect { resource[type: "things", id_attribute: "yes"] }.to raise_error(ArgumentError, "Resource[id_attribute:] must be true or false")
    end

    it "are included in a Model class, and nowhere else" do
      things = resource[type: "things"]
      expect { Class.new { include things } }.to raise_error(ArgumentError, /goes in a Model class \(include Adornment::Model\[\.\.\.\] first\)/)
      expect { Class.new.extend(things) }.to raise_error(ArgumentError, /\Ause include .*, not extend\z/)
      expect { Class.new { prepend things } }.to raise_error(ArgumentError, /\Ause include .*, not prepend\z/)
    end

    it "are shown as written" do
      meta = stub_const("ThingMeta", Models.build(total: Integer))
      expect(resource[type: "things"].inspect).to eq('Adornment::API::JSONAPI::Resource[type: "things", id: :id]')
      expect(resource[type: "things", id: :uuid, meta: meta].to_s)
        .to eq('Adornment::API::JSONAPI::Resource[type: "things", id: :uuid, meta: ThingMeta]')
    end
  end

  describe "the fields" do
    it "hold the id, an Integer or a String" do
      expect(problems_of(thing({ type: "things", id: :uuid })))
        .to eq(["TestEndpoint#show: Thing: the resource id field uuid is not a field of Thing"])
      expect(problems_of(thing(id: boolean)))
        .to eq(["TestEndpoint#show: Thing: the resource id field id must be an Integer or a String"])
    end

    it "have JSON:API member names, other than the resource object's own" do
      expect(problems_of(thing(size: [String, { key: "size.cm" }])))
        .to eq(["TestEndpoint#show: Thing: field size.cm is not a JSON:API member name"])
      expect(problems_of(thing(type: String)))
        .to eq(["TestEndpoint#show: Thing: a field named type would clash with the resource object's own type"])
    end

    it "hold no object with a relationships or links member, at any depth" do
      page = stub_const("Page", Models.build(links: String))
      [page, list[page], map[String, page], Models.build(page: page)].each do |type|
        expect(problems_of(thing(value: type)))
          .to eq(["TestEndpoint#show: Thing: attribute type Page has a member named links, which JSON:API forbids inside attributes"])
      end
    end

    it "may hold an object that nests itself" do
      node = stub_const("Node", Class.new { include Adornment::Model[] })
      node.Field(Adornment::Model::Optional[node], default: nil)
      node.attr_reader(:child)
      model = thing(root: node)
      app = build(endpoint do
        Get "/thing"
        Output R::JSONAPI[model]
        define_method(:show) { { id: 1, root: { child: { child: nil } } } }
      end)
      expect(body_of(request(app, :get, "/thing")).dig("data", "attributes")).to eq("root" => { "child" => { "child" => nil } })
    end
  end

  it "are documented for a class without a name too, with its id's examples as Strings" do
    model = Class.new { include Adornment::Model[] }
    model.include(resource[type: "notes"])
    model.Field(Adornment::Model::Optional[Integer], default: nil, examples: [7, nil])
    model.attr_reader(:id)
    schemas = build(endpoint do
      Post "/notes"
      Output R::JSONAPI[model]
      Params note: R::Parameters::Body[R::JSONAPI[model]]
      define_method(:create) { |note:| note }
    end).openapi.dig("components", "schemas")
    expect(schemas.keys).to include("AnonymousModelRequestDocument", "AnonymousModelDocument")
    expect(schemas.dig("AnonymousModelResource", "properties", "id")).to eq("type" => %w[string null], "examples" => ["7", nil])
  end
end
