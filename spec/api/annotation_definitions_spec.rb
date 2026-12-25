# frozen_string_literal: true

module AnnotationDefinitionsSpec
  include Adornment::API::Parameters

  # The public annotation types are explicit named classes on adornment-core's
  # `Adornment::Annotation[...]` (the value parameters through adornment-model's Field): editors
  # find them, and every construction path (declaration, brackets, bare markers) goes through the
  # class's own initializer.
  RSpec.describe "API annotation definitions" do
    lib = File.expand_path("../../lib/adornment/api", __dir__)

    method_types = [R::Get, R::Post, R::Put, R::Patch, R::Delete, R::Head, R::Options, R::Route, R::Operation, R::Output,
                    R::Raises, R::Params, R::Around]
    fields = [Path, Query, Header, Cookie, Body, Form]
    markers = [*fields, Upload, Request, Response, Dep, Security, SecurityScopes]

    it "are named plain classes defined where an editor can find them" do
      (method_types + markers).each do |type|
        expect(type.name).to start_with("Adornment::API::")
        expect(type.ancestors).not_to include(Data), type.name
        file, = Object.const_source_location(type.name)
        expect(file).to start_with(lib), type.name
      end
      expect(method_types).to all(be < Adornment::Annotation)
      expect(fields).to all(be < Adornment::API::Parameter)
      expect(Adornment::API::Parameter).to be < Adornment::Model::Field
      expect(markers - fields).to all(be < Adornment::API::Marker)
      expect((markers - fields).select { |m| m < Adornment::Annotation }).to eq([])
      expect(Adornment.const_defined?(:ParameterAnnotation, false)).to be(false)
      expect(Security).to equal(R::Security) # also the namespace of the schemes
      expect(Security::APIKeyHeader).to be_a(Class)
      expect(Query.instance_method(:initialize).source_location.first).to end_with("api/parameters.rb")
    end

    it "keep the declaration syntax" do
      klass = Class.new do
        include Adornment::API::Endpoint

        Post "/login"
        Output nil, status: 204
        Raises KeyError
        Params creds: Body[List[String]], request: Request, page: Query[Integer, default: 1]
        def login(creds:, request:, page:) = nil
      end
      expect(klass.annotations_for(:login).map(&:class)).to eq([R::Post, R::Output, R::Raises, R::Params])
      params = klass.annotation(:login, R::Params)
      expect(params[:request]).to eq(Request.new)
      expect(params[:page].provided?(:default)).to be(true)
      expect(params[:creds].provided?(:default)).to be(false)
    end

    it "take their arguments with Ruby's own initializers" do
      expect(R::Output.new(nil, status: 204).status).to eq(204)
      expect { R::Output.new(nil, 204) }.to raise_error(ArgumentError, /wrong number of arguments/)
      expect(R::Route.new(%i[get get post], "/x").methods).to eq(%i[get post])
      expect { R::Get["/x"] }.to raise_error(Adornment::TargetError, /write it as a call above the method/)
      expect(Query[Integer]).to eq(Query.new(Integer))
      expect(Upload.new.type).to eq(R::UploadFile)
      expect(R::Operation.new.tags).to eq([]).and be_frozen
    end

    it "check values in the initializer" do
      expect { Query[Integer, alias: ""] }.to raise_error(ArgumentError, /alias: must be a non-empty String/)
      expect { Query[Integer, min_length: 1] }.to raise_error(Adornment::Model::DefinitionError, /min_length: is not a constraint of Integer/)
      expect { R::Route.new(%i[fetch], "/x") }.to raise_error(ArgumentError, /Route methods must be/)
      default = [+"a"]
      query = Query[List[String], default: default]
      expect(query.default).to be_frozen.and eq(["a"])
      expect(default).not_to be_frozen
      expect { Upload[default: [1]] }.to raise_error(ArgumentError, /default: must be nil/)
      expect { Query[Integer, colour: 1] }.to raise_error(Adornment::Model::DefinitionError, /unknown keyword colour:/)
      expect { R::Params.new(id: Integer) }.to raise_error(ArgumentError, /id: Integer is not an adornment-api parameter annotation/)
    end

    it "keep the options a marker rejects with a reason" do
      expect { Path[Integer, default: 1] }.to raise_error(ArgumentError, /Path\[\.\.\.\] does not take default: \(path parameters are always required/)
      expect { Request[default: nil] }.to raise_error(ArgumentError, /does not take default:/)
      expect { R::Params.new(r: Request, x: Query) }.to raise_error(ArgumentError, /bare Query needs arguments/)
    end

    it "keep absent options out of options and inspection" do
      q = Query[Integer, alias: "q"]
      expect(q.options).to eq(alias: "q")
      expect(q.inspect).to eq('Query[Integer, alias: "q"]')
      expect(q.default).to be_nil
    end
  end
end
