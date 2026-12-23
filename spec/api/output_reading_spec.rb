# frozen_string_literal: true

# An endpoint returns an application object or a Hash; the output's model reads it. How it reads is
# adornment-model's (`validate_attributes`, tested there); this is what the API's output adapter gives.
module OutputReadingSpec
  class Tag
    include Adornment::Model[]

    Field String
    attr_reader :label
  end

  class Item
    include Adornment::Model[]

    Field Integer
    attr_reader :item_id

    Field List[Tag], default: []
    attr_reader :tags

    Field Optional[String], default: Adornment::Model::Unset
    attr_reader :note
  end

  class Keyed
    include Adornment::Model[]

    Field Integer, key: "item.id"
    attr_reader :item_id
  end

  TagRow = Struct.new(:label)
  ItemRow = Struct.new(:item_id, :tags, :secret)
  # A loaded ORM association: a list only through `to_ary`.
  class Records
    def initialize(items) = (@items = items)
    def to_ary = @items
  end

  RSpec.describe "Outputs read from application values" do
    def render(value, model = Item, **) = R::ModelAdapter.new(model, :output, **).render(value)

    written = { item_id: 1, tags: [{ label: "a" }] }.freeze
    {
      "an object, by its declared readers only" => ItemRow.new(1, Records.new([TagRow.new("a")]), "secret"),
      "a Hash with Symbol keys" => { item_id: 1, tags: [{ label: "a" }], secret: "secret" },
      "a Hash with String keys" => { "item_id" => 1, "tags" => [{ "label" => "a" }], "secret" => "secret" },
      "a Hash that holds objects" => { item_id: 1, tags: [TagRow.new("a")] },
      "an instance of the model" => Item.new(item_id: 1, tags: [Tag.new(label: "a")])
    }.each do |what, value|
      it("reads #{what}") { expect(render(value)).to eq(written) }
    end

    it "takes the Symbol key of a Hash that has both, and skips a key that holds Unset" do
      expect(render({ item_id: 1, "item_id" => 2 })).to eq(item_id: 1, tags: [])
      expect(render({ item_id: Adornment::Model::Unset, "item_id" => 2 })).to eq(item_id: 2, tags: [])
    end

    it "writes the output's casing, or a field's own key:" do
      expect(render(ItemRow.new(1, [TagRow.new("a")]), casing: :camel)).to eq("itemId" => 1, "tags" => [{ "label" => "a" }])
      expect(render({ item_id: 1 }, Keyed)).to eq("item.id" => 1)
      expect(render({ "item.id" => 1 }, Keyed)).to eq("item.id" => 1)
    end

    it "gives the model's Failure for a value that does not fit, with the path and the value read" do
      failure = render(ItemRow.new(1, [TagRow.new("a"), TagRow.new(2)]))
      expect(failure.errors.map { |error| [error.path, error.code, error.input] }).to eq([[[:tags, 1, :label], :string_type, 2]])
      expect(render("text").errors.map(&:code)).to eq([:model_type])
    end

    it "compiles the reading when the adapter is built" do
      adapter = R::ModelAdapter.new(Item, :output)
      expect(Item).not_to receive(:__model_compile_attributes!)
      expect(adapter.render({ item_id: 1 })).to eq(item_id: 1, tags: [])
    end
  end
end
