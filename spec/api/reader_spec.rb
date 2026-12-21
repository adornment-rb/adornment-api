# frozen_string_literal: true

# Output adapters read return values with a Reader::Plan compiled from the model's IR when the
# app is built; the JSON:API writer reads with Reader.read. Both must read every value alike.
module ReaderSpec
  M = Adornment::Model

  class Tag
    include Adornment::Model[]

    Field String
    attr_reader :label
  end

  class Item
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field List[String], default: []
    attr_reader :names

    Field List[Tag], default: []
    attr_reader :tags

    Field Optional[Tag], default: nil
    attr_reader :main

    Field Map[String, Tag], default: {}
    attr_reader :by_name

    Field Map[String, Integer], default: {}
    attr_reader :counts

    Field List[List[Tag]], default: []
    attr_reader :grid
  end

  TagStruct = Struct.new(:label)
  ItemData = Data.define(:id, :names, :tags)
  class Records
    def initialize(items) = (@items = items)
    def to_ary = @items
  end
  class Loose < Hash; end

  RSpec.describe R::Reader::Plan do
    plan = R::Reader::Plan.build(Item)
    tag = { label: "a" }
    values = [
      nil, 1, "x", :x, [1], true, Object.new,
      { id: 1 }, { "id" => 1, id: 2 }, { id: 1, "names" => %w[a b], names: ["c"] },
      { id: 1, names: %w[a b].freeze, tags: [tag, { "label" => "b" }, nil, TagStruct.new("c")] },
      { id: 1, tags: Records.new([tag, TagStruct.new("d")]), main: TagStruct.new("m") },
      { id: 1, tags: "not a list", names: Records.new(%w[x y]), main: "not a model" },
      { id: 1, by_name: { "a" => tag, "b" => TagStruct.new("b"), "c" => nil }, counts: { "a" => 1 } },
      { id: 1, by_name: "not a map", grid: [[tag], [TagStruct.new("g"), nil], nil] },
      { id: 1, tags: [Tag.validate!({ "label" => "kept" })] },
      Hash.new { |_, key| key == :id ? 9 : nil }.merge(names: ["d"]),
      Loose[:id, 3, "names", ["l"]],
      { "id" => 1 }.compare_by_identity,
      ItemData.new(id: 4, names: %w[p], tags: [tag]), TagStruct.new("not an item"),
      Item.validate!({ "id" => 5 })
    ].freeze

    values.each_with_index do |value, index|
      it "reads value #{index} as Reader.read does" do
        expect(plan.read(value)).to eq(R::Reader.read(Item, value))
      end
    end

    it "keeps a plain Array of scalars as it is, and copies anything else as Reader.read does" do
      names = %w[a b]
      expect(plan.read({ id: 1, names: names })["names"]).to equal(names)
      expect(plan.read({ id: 1, names: Records.new(names) })["names"]).to eq(names)
    end

    it "is what output adapters read with (Reader.read walks the IR on every value)" do
      adapter = R::ModelAdapter.new(Item, :output)
      expect(R::Reader).not_to receive(:read)
      expect(adapter.render({ id: 1, tags: [tag] })).to eq(id: 1, names: [], tags: [{ label: "a" }], main: nil, by_name: {}, counts: {}, grid: [])
    end

    it "is frozen with every nested plan" do
      expect(plan).to be_frozen
      expect(plan.instance_variable_get(:@fields)).to all(be_frozen)
    end
  end
end
