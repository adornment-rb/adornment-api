# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module DependenciesSpec
  include Adornment::API::Parameters

  # Dep[SomeClass] only: constructors declare their own parameters.
  RSpec.describe "dependencies (Dep[Class])" do
    let(:out) { Models.build(v: ANY) }

    # A dependency class activated for Params (and Raises) by including Parameters.
    def dependency(name, &body)
      klass = Class.new
      stub_const(name, klass)
      klass.include(R::Deps[])
      klass.class_eval(&body) if body
      klass
    end

    before do
      built = @built = []
      dependency("Clock") do
        define_method(:initialize) { built << :clock }
        def now = 42
      end
      dependency("Paging") do
        attr_reader :page, :size

        Params page: Query[Integer, default: 1, ge: 1], size: Query[Integer, default: 10]
        def initialize(page:, size:)
          (@page = page
           @size = size)
        end
      end
      dependency("Greeter") do
        attr_reader :clock, :trace

        Params clock: Dep[Clock], trace: Header[String, alias: "X-Trace", default: "-"], request: Request
        def initialize(clock:, trace:, request:)
          @clock = clock
          @trace = "#{trace} #{request.path}"
        end
      end
    end

    it "builds Dep[SomeClass] with its constructor's parameters, which are read like an action's" do
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params greeter: Dep[Greeter], paging: Dep[Paging]
        define_method(:x) { |greeter:, paging:| { v: [greeter.clock.now, greeter.trace, paging.page, paging.size] } }
      end
      app = build(klass)
      expect(body_of(request(app, :get, "/x?page=2", env: { "HTTP_X_TRACE" => "t" }))).to eq("v" => [42, "t /x", 2, 10])
      expect(body_of(request(app, :get, "/x"))).to eq("v" => [42, "- /x", 1, 10])
    end

    it "reports a dependency's parameters in the same 422 as the action's" do
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params limit: Query[Integer], paging: Dep[Paging]
        define_method(:x) { |limit:, paging:| { v: 1 } }
      end
      app = build(klass)
      expect(body_of(request(app, :get, "/x?page=0&size=a"))["detail"].map { |d| d.values_at("type", "loc") }).to eq([
                                                                                                                       ["greater_than_equal", %w[query page]], ["int_parsing", %w[query size]], ["missing", %w[query limit]]
                                                                                                                     ])
    end

    it "builds one instance per request, shared by the action and other dependencies; cache: false builds a fresh one" do
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params clock: Dep[Clock], greeter: Dep[Greeter], fresh: Dep[Clock, cache: false]
        define_method(:x) do |clock:, greeter:, fresh:|
          { v: [clock.equal?(greeter.clock), fresh.equal?(clock)] }
        end
      end
      app = build(klass)
      expect(body_of(request(app, :get, "/x"))).to eq("v" => [true, false])
      request(app, :get, "/x")
      expect(@built).to eq(%i[clock clock clock clock]) # per request: the cached one and the fresh one
    end

    it "reads a Path parameter declared by a dependency" do
      dependency("Board") do
        attr_reader :id

        Params board_id: Path[Integer]
        def initialize(board_id:) = (@id = board_id)
      end
      out = self.out
      klass = endpoint do
        Get "/boards/{board_id}"
        Output out
        Params board: Dep[Board]
        define_method(:x) { |board:| { v: board.id } }
      end
      expect(body_of(request(build(klass), :get, "/boards/7"))).to eq("v" => 7)
    end

    it "is a plain class for direct Ruby calls" do
      expect(Paging.new(page: 3, size: 4).page).to eq(3)
    end

    it "ignores constructor defaults: every declared keyword is passed, from the annotation" do
      dependency("Window") do
        attr_reader :values

        Params from: Query[Integer, default: 1], to: Query[Integer]
        def initialize(from: 50, to: 60) = (@values = [from, to])
      end
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params window: Dep[Window]
        define_method(:x) { |window:| { v: window.values } }
      end
      app = build(klass)
      expect(body_of(request(app, :get, "/x?to=2"))).to eq("v" => [1, 2])
      expect(body_of(request(app, :get, "/x"))["detail"]).to eq([{ "loc" => %w[query to], "msg" => "Field required", "type" => "missing" }])
      expect(Window.new.values).to eq([50, 60])
    end

    it "allows constructors without parameters and without Params, inherited Object#initialize included" do
      stub_const("Plain", Class.new)
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params plain: Dep[Plain], clock: Dep[Clock]
        define_method(:x) { |plain:, clock:| { v: [plain.class.name, clock.now] } }
      end
      expect(body_of(request(build(klass), :get, "/x"))).to eq("v" => ["Plain", 42])
    end

    it "checks wire names across the action and every dependency, counting a cached dependency once" do
      dependency("Tenant") do
        Params tenant_id: Header[Integer, alias: "X-Tenant-ID"]
        def initialize(tenant_id:) = tenant_id
      end
      dependency("Users") do
        Params tenant: Dep[Tenant], page: Query[Integer, default: 1]
        def initialize(tenant:, page:) = page
      end
      out = self.out
      shared = endpoint("SharedEndpoint") do
        Get "/x"
        Output out
        Params users: Dep[Users], tenant: Dep[Tenant], again: Dep[Tenant, cache: false]
        define_method(:x) { |users:, tenant:, again:| { v: 1 } }
      end
      expect { build(shared) }.not_to raise_error
      clash = endpoint("ClashEndpoint") do
        Get "/y"
        Output out
        Params users: Dep[Users], page: Query[Integer], tenant: Header[String, alias: "x-tenant-id"]
        define_method(:y) { |users:, page:, tenant:| { v: 1 } }
      end
      expect(registry_problems { build(clash) }).to contain_exactly(
        'ClashEndpoint#y: page:, Users#initialize page: all read the query name "page"',
        'ClashEndpoint#y: tenant:, Tenant#initialize tenant_id: all read the header name "x-tenant-id"'
      )
    end

    it "checks the request body across the action and its dependencies" do
      dependency("Draft") { Params text: Body[String]; def initialize(text:) = text }
      dependency("Titled") { Params title: Body[String, embed: true]; def initialize(title:) = title }
      problems = registry_problems do
        build(endpoint do
          Post "/form"
          Output nil, status: 204
          Params draft: Dep[Draft], name: Form[String]
          define_method(:form) { |draft:, name:| nil }

          Post "/embedded"
          Output nil, status: 204
          Params titled: Dep[Titled], title: Body[String]
          define_method(:embedded) { |titled:, title:| nil }
        end)
      end
      expect(problems).to eq(["TestEndpoint#form: Body and Form/Upload parameters cannot be combined (a request has one body)",
                              'TestEndpoint#embedded: title:, Titled#initialize title: all read the body key "title"'])
    end

    describe "stubs (replacing a dependency in tests)" do
      let(:base) do
        out = self.out
        klass = endpoint do
          Get "/x"
          Output out
          Params greeter: Dep[Greeter]
          define_method(:x) { |greeter:| { v: greeter.trace } }
        end
        app_class(klass)
      end

      it "replaces a class in a subclass without touching the app class; unstub restores it" do
        stubbed = Class.new(base) { stub Greeter, Struct.new(:trace).new("fake") }
        expect(body_of(request(stubbed.new, :get, "/x"))).to eq("v" => "fake")
        expect(body_of(request(base.new, :get, "/x"))).to eq("v" => "- /x")
        expect(body_of(request(Class.new(stubbed) { unstub Greeter }.new, :get, "/x"))).to eq("v" => "- /x")
        expect(@built).to eq(%i[clock clock]) # the stubbed app never built Greeter's Clock
      end

      it "does not read a stubbed constructor, nor document its parameters" do
        dependency("Broken") { def initialize(positional) = positional }
        out = self.out
        klass = endpoint do
          Get "/x"
          Output out
          Params thing: Dep[Broken]
          define_method(:x) { |thing:| { v: thing } }
        end
        app = Class.new(app_class(klass, info: { title: "T", version: "1" })) { stub Broken, "ok" }.new
        expect(body_of(request(app, :get, "/x"))).to eq("v" => "ok")
        expect(app.openapi.dig("paths", "/x", "get").keys).not_to include("parameters")
      end

      it "rejects stubs nobody uses, and anything but a class" do
        expect(registry_problems { Class.new(base) { stub Paging, 1 }.new }).to include("stub Paging: nothing in the app uses Dep[Paging]")
        expect { Class.new(R::App) { stub :repo, 1 } }.to raise_error(ArgumentError, "stub takes a dependency class or a security scheme, got :repo")
      end
    end

    it "has no provide, symbol keys or built-in keys" do
      expect(R::App).not_to respond_to(:provide)
      expect { Dep[:store] }
        .to raise_error(ArgumentError, "Dep[...] Dep takes a class or a security scheme, got :store; symbol keys are not supported: write Dep[SomeClass]")
      expect { Dep[Comparable] }.to raise_error(ArgumentError, /Dep takes a class or a security scheme, got Comparable/)
    end

    it "reports invalid constructors and cycles with the full path" do
      dependency("Store") { def initialize(url:) = url }
      dependency("Repo") { Params store: Dep[Store]; def initialize(store:) = store }
      dependency("Positional") { def initialize(x) = x }
      dependency("Loose") { def initialize(page: 1, **rest) = page }
      dependency("Defaults") { def initialize(limit: 10) = limit } # Ruby defaults do not replace Params
      stub_const("Unimported", Class.new { def initialize(token: Header[String]) = token }) # never evaluated
      cycle_b = dependency("CycleB") {} # Params evaluates Dep[CycleB] where it is written: declare first
      dependency("CycleA") { Params b: Dep[CycleB]; def initialize(b:) = b }
      cycle_b.class_eval { Params a: Dep[CycleA]; def initialize(a:) = a }
      out = self.out
      klass = endpoint do
        Get "/x"
        Output out
        Params repo: Dep[Repo], pos: Dep[Positional], loose: Dep[Loose], defaults: Dep[Defaults], plain: Dep[Unimported],
               a: Dep[CycleA]
        define_method(:x) do |repo:, pos:, loose:, defaults:, plain:, a:|
          { v: 1 }
        end
      end
      problems = registry_problems { build(klass) }
      expect(problems).to include(
        "TestEndpoint#x -> Repo -> Store#initialize: its keyword parameters url: have no Params declaration",
        "TestEndpoint#x -> Positional#initialize: only keyword parameters can be declared; got positional parameter x",
        "TestEndpoint#x -> Loose#initialize: only keyword parameters can be declared; got keyword rest parameter rest",
        "TestEndpoint#x -> Defaults#initialize: its keyword parameters limit: have no Params declaration",
        "TestEndpoint#x -> Unimported#initialize: its keyword parameters token: have no Params declaration",
        "dependency cycle: TestEndpoint#x -> CycleA -> CycleB -> CycleA"
      )
      expect(problems.grep(/cycle/).size).to eq(1)
    end

    # The problems of an app whose only action takes this dependency.
    def problems_with(klass)
      registry_problems do
        build(endpoint do
          Get "/x"
          Output nil, status: 204
          Params found: Dep[klass]
          define_method(:x) { |found:| nil }
        end)
      end
    end

    it "reports a cycle that is all there is wrong" do
      node = dependency("Node")
      node.class_eval { Params parent: Dep[Node]; def initialize(parent:) = parent }
      expect(problems_with(node)).to eq(["dependency cycle: TestEndpoint#x -> Node -> Node"])
    end

    it "reports a constructor parameter that cannot be read" do
      model = stub_const("ItemIn", Models.build(name: String))
      klass = dependency("Items") { Params items: Query[List[model]]; def initialize(items:) = items }
      expect(problems_with(klass)).to contain_exactly(/\ATestEndpoint#x -> Items#initialize: items: Query\[T\] needs a scalar, a list of scalars/)
    end

    it "reports a Raises above no method" do
      klass = dependency("Unfinished")
      app = app_class(endpoint do
        Get "/x"
        Output nil, status: 204
        Params found: Dep[klass]
        define_method(:x) { |found:| nil }
      end)
      klass.class_eval { Raises R::NotFound }
      expect(registry_problems { app.new }).to contain_exactly(/\ATestEndpoint#x -> Unfinished#initialize: Unfinished: 1 declaration\(s\) not attached/)
    end

    it "checks constructor signatures against Params when they are defined" do
      expect { dependency("Rest") { Params page: Query[Integer]; def initialize(page:, **rest) = page } }
        .to raise_error(Adornment::DefinitionError, /Rest#initialize: only keyword parameters can be declared; got keyword rest parameter rest/)
      expect { dependency("Partial") { Params page: Query[Integer]; def initialize(page:, size: 10) = page } }
        .to raise_error(Adornment::DefinitionError, /size: not declared in Params/)
    end
  end
end
