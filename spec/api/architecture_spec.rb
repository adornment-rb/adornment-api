# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module ArchitectureSpec
  include Adornment::API::Parameters

  PARSER = defined?(::Ruby::Prism) ? ::Ruby::Prism : (require("prism"); ::Prism)

  # The guarantees of the build/request split (docs/architecture.md): everything is decided when the
  # app is built; a request runs only compiled objects.
  RSpec.describe "architecture" do
    let(:out) { Models.build(v: ANY) }

    before do
      stub_const("Paging", Class.new do
        include R::Deps[]

        attr_reader :page

        Params page: Query[Integer, default: 1]
        def initialize(page:) = (@page = page)
      end)
      stub_const("KEY", R::Security::APIKeyQuery.new(name: "key"))
      stub_const("NameIn", Models.build(name: String))
    end

    def full_app = build(full_endpoint, strict: true)

    def full_endpoint
      out = self.out
      endpoint do
        Get "/items/{id}"
        Output out
        Params id: Path[Integer], paging: Dep[Paging], key: Security[KEY], request: Request
        define_method(:show) { |id:, paging:, key:, request:| { v: [id, paging.page, key, request.path] } }

        Post "/items"
        Output out, status: 201
        Params item: Body[NameIn], response: Response
        define_method(:create) { |item:, response:| { v: item.name } }

        Get "/ping"
        Output out
        define_method(:ping) { { v: "pong" } }
      end
    end

    describe "request time" do
      it "runs no adornment-core code, and nothing from the compiler or the OpenAPI generator" do
        app = full_app
        # real paths: Ruby records loaded files by real path, and a checkout may contain symlinks
        core = File.realpath(File.join(Gem.loaded_specs.fetch("adornment-core").full_gem_path, "lib"))
        lib = File.realpath(LIB)
        boot_only = [File.join(lib, "adornment/api/compiler"), File.join(lib, "adornment/api/openapi.rb")]
        expect($LOADED_FEATURES.grep(/\A#{Regexp.escape(core)}/)).not_to be_empty # the prefixes are not vacuous
        called = []
        runtime = []
        trace = TracePoint.new(:call, :c_call) do |tp|
          path = tp.path.to_s
          called << "#{path}:#{tp.method_id}" if path.start_with?(core) || boot_only.any? { |prefix| path.start_with?(prefix) }
          runtime << tp.method_id if path.start_with?(File.join(lib, "adornment/api/runtime/handler.rb"))
        end
        responses = trace.enable do
          [request(app, :get, "/items/7?page=2&key=k"), request(app, :post, "/items", json: { name: "a" }),
           request(app, :post, "/items", json: {}), request(app, :get, "/ping"), request(app, :get, "/items/7")]
        end
        expect(responses.map(&:status)).to eq([200, 201, 422, 200, 401])
        expect(runtime).to include(:call) # the trace saw the request path
        expect(called).to eq([])
      end

      it "builds a request context only for operations that read more than path values" do
        app = full_app
        allow(R::Runtime::Context).to receive(:new).and_call_original
        request(app, :get, "/ping")
        expect(R::Runtime::Context).not_to have_received(:new)
        v_out = Models.build(v: Integer) # a model is defined before (not inside) the endpoint body
        path_only = build(endpoint("PathOnlyEndpoint") do
          Get "/p/{id}"
          Output v_out
          Params id: Path[Integer]
          define_method(:p) { |id:| { v: id } }
        end)
        expect(body_of(request(path_only, :get, "/p/4"))).to eq("v" => 4)
        expect(R::Runtime::Context).not_to have_received(:new)
        request(app, :get, "/items/7?key=k")
        expect(R::Runtime::Context).to have_received(:new).once
      end

      it "parses the query string once per request, shared by parameters and security schemes" do
        app = full_app
        parser = Rack::Utils.default_query_parser
        allow(parser).to receive(:parse_query).and_call_original
        expect(body_of(request(app, :get, "/items/7?page=3&key=k"))).to eq("v" => [7, 3, "k", "/items/7"])
        expect(parser).to have_received(:parse_query).once
      end

      it "answers a missing body with 422 for embedded Body parameters" do
        stub_const("ItemIn", Models.build(name: String))
        out = self.out
        app = build(endpoint do
          Post "/x"
          Output out
          Params item: Body[ItemIn], note: Body[String, default: "-"]
          define_method(:x) { |item:, note:| { v: [item, note] } }
        end, strict: true)
        response = request(app, :post, "/x")
        expect([response.status, body_of(response)["detail"]])
          .to eq([422, [{ "type" => "missing", "loc" => %w[body item], "msg" => "Field required" }]])
        expect(body_of(request(app, :post, "/x", json: { item: { name: "a" } }))).to eq("v" => [{ "name" => "a" }, "-"])
      end
    end

    describe "build time" do
      it "reads parameters from registered metadata with reflection: one read per level, no source parsing" do
        reads = []
        allow(R::Signatures).to receive(:read).and_wrap_original do |original, methods|
          reads << methods.map { |owner, name, _| [owner, name] }
          original.call(methods)
        end
        %i[parse parse_file].each { |method| expect(PARSER).not_to receive(method) }
        build(full_endpoint, strict: true, lint: false)
        expect(reads.size).to eq(2) # the actions, then the Paging constructor
        expect(reads.last).to eq([[Paging, :initialize]])

        reads.clear
        left = Class.new { include R::Deps[]; Params a: Query[Integer, default: 1]; def initialize(a:) = a }

        right = Class.new { include R::Deps[]; Params b: Query[Integer, default: 1]; def initialize(b:) = b }

        out = self.out
        both = endpoint("BothEndpoint") do
          Get "/both"
          Output out
          Params left: Dep[left], right: Dep[right]
          define_method(:both) { |left:, right:| { v: 1 } }
        end
        build(both, lint: false)
        expect(reads).to eq([[[both, :both]], [[left, :initialize], [right, :initialize]]]) # one read per level
      end

      it "decides at build time what builds each dependency: stub, scheme or class" do
        app = Class.new(app_class(full_endpoint, strict: true)) { stub Paging, Struct.new(:page).new(9) }.new
        roots = app.operations.find { |op| op.method_name == :show }.plan.roots
        expect(roots.map(&:class)).to eq([R::Runtime::StubNode, R::Runtime::SchemeNode])
        expect(body_of(request(app, :get, "/items/1?key=k"))["v"]).to eq([1, 9, "k", "/items/1"])
      end

      it "freezes every compiled object" do
        app = full_app
        handler = app.operations.first
        compiled = [app, handler, handler.plan, handler.output, *handler.plan.params, *handler.plan.roots,
                    *handler.output.responses.values, *handler.output.header_specs.values]
        expect(compiled).to all(be_frozen)
      end

      it "snapshots from mappings when the app is built" do
        stub_const("LateError", Class.new(StandardError))
        stub_const("LateHTTPError", Class.new(R::HTTPError[status: 503]))
        out = self.out
        klass = endpoint("LateEndpoint") do
          Get "/late"
          Output out
          Raises LateHTTPError
          define_method(:late) { raise LateError }
        end
        before = build(klass)
        LateHTTPError.from(LateError)
        after = build(klass)
        expect([request(before, :get, "/late", env: { "rack.errors" => StringIO.new }).status, request(after, :get, "/late").status])
          .to eq([500, 503])
      end
    end
  end
end
