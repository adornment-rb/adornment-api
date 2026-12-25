# frozen_string_literal: true

# `JSONAPI.serialize`: documents written outside an action.
RSpec.describe "JSON:API documents outside an action" do
  let(:tag) do
    stub_const("Tag", Class.new { include Adornment::Model[] }).tap do |model|
      model.include(R::JSONAPI::Resource[type: "tags"])
      { id: Integer, label: String }.each do |name, type|
        model.Field(type)
        model.attr_reader(name)
      end
    end
  end
  let(:ruby) { { type: "tags", id: "1", attributes: { label: "ruby" } } }

  def serialize(data, collection: false, **options) = R::JSONAPI.serialize(data, model: tag, collection: collection, **options)

  it "holds one resource, or null" do
    expect(serialize({ id: 1, label: "ruby" })).to eq(data: ruby)
    expect(serialize(nil)).to eq(data: nil)
  end

  it "holds a collection: an Array, or an object that converts to one" do
    rows = Struct.new(:to_ary).new([{ id: 1, label: "ruby" }])
    expect(serialize([], collection: true)).to eq(data: [])
    expect(serialize(rows, collection: true)).to eq(data: [ruby])
    expect { serialize(nil, collection: true) }.to raise_error(ArgumentError, "a collection needs an Array, got nil")
  end

  it "takes the class of the document's meta" do
    meta_model = stub_const("TagsMeta", Models.build(total_count: Integer))
    expect(serialize([], collection: true, meta: { total_count: 3 }, meta_model: meta_model, casing: :camel))
      .to eq(data: [], meta: { "totalCount" => 3 })
  end

  it "knows two ways to treat conflicting representations" do
    expect { serialize(nil, conflicts: :last) }.to raise_error(ArgumentError, "conflicts must be :raise or :first, got :last")
  end
end
