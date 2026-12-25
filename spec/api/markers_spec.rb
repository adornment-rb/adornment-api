# frozen_string_literal: true

module MarkersSpec
  include Adornment::API::Parameters

  # The value parameters (`Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`) are adornment-model
  # Fields (`Adornment::API::Parameter`); the others are plain immutable objects of adornment-api
  # (`Adornment::API::Marker`).
  RSpec.describe "parameter markers" do
    fields = [Path, Query, Header, Cookie, Body, Form]
    markers = [Upload, Request, Response, Dep, Security, SecurityScopes]

    it "declare their fields explicitly and answer a supported parameter kind" do
      markers.each do |marker|
        expect(marker::ARGUMENTS).to be_frozen.and(all(be_a(Symbol))), marker.name
        expect(marker::OPTIONS).to be_frozen.and(all(be_a(Symbol))), marker.name
      end
      fields.each { |field| expect(field::OPTIONS).to be_frozen.and(all(be_a(Symbol))), field.name }
      (fields + markers).each { |marker| expect(Adornment::API::Rules::KINDS).to include(marker.parameter_kind), marker.name }
      expect(Query[Integer].parameter_kind).to eq(:query)
      expect(Security[Class.new].parameter_kind).to eq(:dep)
      expect(Request.new.parameter_kind).to eq(:request)
    end

    it "build with brackets the same as new, through each marker's own initializer" do
      expect(Query[Integer, default: 1]).to eq(Query.new(Integer, default: 1))
      expect(Upload[].type).to eq(Adornment::API::UploadFile)
      expect { Query[] }.to raise_error(ArgumentError, /wrong number of arguments/)
      expect { Body[Integer, colour: 1] }.to raise_error(Adornment::Model::DefinitionError, /unknown keyword colour:/)
      expect { Dep[Class.new, cache: 1] }.to raise_error(ArgumentError, /cache: must be true or false/)
      expect { Path[Optional[Integer]] }.to raise_error(ArgumentError, /Path takes a scalar type/)
    end

    it "tell an omitted option from an explicit nil and from false" do
      omitted = Header[Optional[String]]
      with_nil = Header[Optional[String], default: nil]
      with_false = Body[Integer, embed: false]
      expect([omitted.provided?(:default), with_nil.provided?(:default)]).to eq([false, true])
      expect([omitted.default, with_nil.default]).to eq([nil, nil])
      expect(omitted.options).to eq({})
      expect(with_nil.options).to eq(default: nil)
      expect(with_false.provided?(:embed)).to be(true)
      expect(with_false.options).to eq(embed: false)
      expect(Body[Integer].provided?(:embed)).to be(false)
      expect(omitted).not_to eq(with_nil)
      expect(omitted.instance_variables).to eq(%i[@type @constraints])
    end

    it "keep options in declaration order and inspect as written" do
      query = Query[Integer, title: "Page", alias: "p", default: 1, ge: 1]
      expect(query.options.keys).to eq(%i[default alias title])
      expect(query.options).to be_frozen
      expect(query.constraints).to eq(ge: 1)
      expect(query.inspect).to eq('Query[Integer, default: 1, alias: "p", title: "Page", ge: 1]')
      expect(query.to_s).to eq(query.inspect)
      expect(Request.new.inspect).to eq("Request[]")
      expect(Upload[].inspect).to eq("Upload[Adornment::API::UploadFile]")
      expect(Dep[String, cache: false].inspect).to eq("Dep[String, cache: false]")
      expect(Body[Integer, embed: true].inspect).to eq("Body[Integer, embed: true]")
      anonymous = Class.new(Upload)
      expect(anonymous.new.inspect).to eq("#{anonymous.inspect}[Adornment::API::UploadFile]")
      absent = Adornment::API::Marker::ABSENT # what an omitted option holds while a marker is built
      expect([absent.inspect, absent.to_s]).to all(eq("Adornment::API::Marker::ABSENT"))
    end

    it "compare and hash by class and supplied fields" do
      a = Query[List[String], default: %w[a], alias: "q"]
      b = Query.new(List[String], default: %w[a], alias: "q")
      expect(a).to eq(b)
      expect(a).to eql(b)
      expect(a.hash).to eq(b.hash)
      expect({ a => 1 }[b]).to eq(1)
      expect(a).not_to eq(Header[List[String], default: %w[a], alias: "q"]) # another class
      expect(Request.new).to eq(Request.new)
      expect({ Request.new => 1 }[Request.new]).to eq(1)
      expect(Query[Optional[Integer]].hash).not_to eq(Query[Optional[Integer], default: nil].hash)
      expect(Query[Integer, default: 1].hash).not_to eq(Query[Integer, default: 2].hash)
      expect(Query[Integer, ge: 1]).not_to eq(Query[Integer, ge: 2])
    end

    it "are frozen, with deep-frozen copies of the caller's objects" do
      default = [+"a"]
      examples = [{ "x" => +"y" }]
      extra = { "x-flag" => [+"z"] }
      query = Query[List[String], default: default, examples: examples, json_schema_extra: extra]
      expect(query).to be_frozen
      expect(query.default).to be_frozen.and eq(default)
      expect(query.default.first).to be_frozen
      expect(query.examples).to be_frozen.and eq(examples)
      expect(query.examples.first["x"]).to be_frozen
      expect(query.json_schema_extra["x-flag"]).to be_frozen
      expect([default, default.first, examples, examples.first, extra, extra["x-flag"]]).to all(satisfy { |v| !v.frozen? })
      expect { query.instance_variable_set(:@type, String) }.to raise_error(FrozenError)
      scheme = Class.new
      expect(Security[scheme, scopes: ["a"]].type).to equal(scheme) # classes are kept by reference
    end

    it "are adornment-model Fields (value parameters), compiled as they are" do
      page = Query[Integer, default: 1, ge: 1]
      expect(page).to be_a(Adornment::Model::Field).and be_a(Adornment::API::Parameter)
      adapter = Adornment::Model::TypeAdapter[page]
      expect(adapter.validate("2")).to eq(2)
      expect(adapter.validate("0").errors.map(&:code)).to eq([:greater_than_equal])
      expect(Request.new).not_to be_a(Adornment::Annotation)
      expect(Adornment::Model::Field::DECLARED_AT.keys).not_to include(page) # a parameter never attaches to a reader
    end

    it "name the line they are written on in a type or constraint error" do
      line = __LINE__ + 1
      expect { Query[List[Integer], max_length: 5] }
        .to raise_error(Adornment::Model::DefinitionError, /\A#{Regexp.escape(__FILE__)}:#{line}: max_length: is not a constraint of List/)
    end

    it "are validated by Params through parameter_kind" do
      expect { R::Params.new(id: Integer) }.to raise_error(ArgumentError, /id: Integer is not an adornment-api parameter annotation/)
      lookalike = Data.define(:type) { def self.parameter_kind = :query }
      expect { R::Params.new(id: lookalike.new(Integer)) }.to raise_error(ArgumentError, /is not an adornment-api parameter annotation/)
      unsupported = Class.new(Query) { def self.parameter_kind = :matrix }
      expect { R::Params.new(id: unsupported[Integer]) }
        .to raise_error(ArgumentError, /id: .* has an unsupported parameter kind :matrix/)
      params = R::Params.new(id: Path[Integer], request: Request)
      expect(params[:request]).to eq(Request.new)
      expect(params.parameters.values.map(&:parameter_kind)).to eq(%i[path request])
    end
  end
end
