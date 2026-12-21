# frozen_string_literal: true

# `include Adornment::API::Deps[]` marks a dependency class whose constructor declares what it
# needs; `Parameters` alone only makes the markers visible.
RSpec.describe "Adornment::API::Deps" do
  it "activates a class for Params and Raises above def initialize, with the markers visible" do
    klass = Class.new do # a block body: constants resolve lexically, so the marker is qualified
      include Adornment::API::Deps[]

      Params page: R::Parameters::Query[Integer, default: 1]
      def initialize(page:) = (@page = page)
    end
    expect(klass.include?(Adornment::API::Deps)).to be(true)
    expect(klass.const_get(:Query)).to equal(R::Parameters::Query)
    expect(klass.annotation(:initialize, R::Params).parameters).to eq(page: R::Parameters::Query[Integer, default: 1])
    expect(klass).to respond_to(:Raises)
    expect(Adornment::API::Deps[]).to equal(Adornment::API::Deps[])
    expect(Adornment::API::Deps[].inspect).to eq("Adornment::API::Deps[]")
  end

  it "requires the brackets and takes no arguments" do
    expect { Class.new { include Adornment::API::Deps } }
      .to raise_error(ArgumentError, "use include Adornment::API::Deps[], not bare Adornment::API::Deps")
    expect { Class.new { prepend Adornment::API::Deps } }.to raise_error(ArgumentError, /not prepend/)
    expect { Object.new.extend(Adornment::API::Deps) }.to raise_error(ArgumentError, /not extend/)
    expect { Adornment::API::Deps[cache: true] }
      .to raise_error(ArgumentError, "Adornment::API::Deps[] takes no arguments, got cache: true")
  end

  it "is for classes only" do
    expect { Module.new { include Adornment::API::Deps[] } }
      .to raise_error(ArgumentError, /include Adornment::API::Deps\[\] in a class, not in/)
  end

  it "leaves Parameters alone a constants module: it activates nothing" do
    klass = Class.new { include Adornment::API::Parameters }
    expect(klass.const_get(:Query)).to equal(R::Parameters::Query)
    expect(Adornment.activated?(klass)).to be(false)
    expect(klass.include?(Adornment::API::Deps)).to be(false)
    expect { klass.class_eval { Params page: R::Parameters::Query[Integer] } }.to raise_error(NoMethodError, /Params/)
  end
end
