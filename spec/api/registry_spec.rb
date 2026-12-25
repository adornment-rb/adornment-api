# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module RegistrySpec
  include Adornment::API::Parameters

  RSpec.describe "closed registry" do
    let(:out) { Models.build(v: ANY) }

    before do
      stub_const("PlainError", Class.new(StandardError))
      stub_const("ReservedFieldError", Class.new(R::HTTPError[status: 400]) do
        Field(String)
        attr_reader :detail
      end)
      stub_const("SameCodeError", Class.new(R::HTTPError[status: 400, code: "reserved_field"]))
    end

    it "raises one RegistryError listing every problem, once each" do
      out = self.out
      broken = endpoint("BrokenEndpoint") do
        Get "/items/{id}"
        Output out
        Params ident: Path[Integer]
        define_method(:wrong_names) { |ident:| { v: 1 } }

        Get "/rest"
        Output out
        define_method(:rest) { |*args, **opts, &blk| { v: 1 } }

        Get "/optional"
        Output out
        define_method(:optional) { |x = 1| { v: 1 } }

        Get "/no-output"
        define_method(:no_output) { { v: 1 } }

        Get "/adapters"
        Output String
        Raises [PlainError, ReservedFieldError, SameCodeError]
        define_method(:adapters) { { v: 1 } }

        Get "/status"
        Output out, status: 99
        define_method(:bad_status) { { v: 1 } }

        Post "/header-types"
        Output out, headers: { "X-Float" => Float, "X-Sym" => Symbol }, status: 201
        define_method(:header_types) { { v: 1 } }

        Get "/route-metadata"
        Operation extra: "x"
        Output out
        define_method(:bad_extra) { { v: 1 } }

        Get "/bad/{id:Float}"
        Output out
        Params id: Path[Float]
        define_method(:bad_path) { |id:| { v: 1 } }

        Get "/private"
        Output out
        define_method(:hidden) { { v: 1 } }
        private :hidden

        Get "/dup"
        Operation id: "dupA"
        Output out
        define_method(:dup_a) { { v: 1 } }

        Get "/dup/"
        Output out
        define_method(:dup_b) { { v: 1 } }

        define_method(:initialize) { |*| super }
      end
      other = endpoint("Other::BrokenEndpoint") do
        Get "/other"
        Operation id: "dupA"
        Output out
        define_method(:dup_a) { { v: 1 } }
      end
      empty = endpoint("EmptyEndpoint")
      leftover = endpoint("LeftoverEndpoint") do
        Get "/ok"
        Output out
        define_method(:ok) { { v: 1 } }
        Operation(summary: "dangling") # declared, never attached to a method
      end

      problems = registry_problems { build(broken, other, empty, leftover, String, lint: true) }
      expect(problems).to include(
        "BrokenEndpoint#wrong_names: the route template /items/{id} has {id} but the Path parameters are ident:",
        "BrokenEndpoint#rest: only keyword parameters can be declared; got positional rest parameter args, keyword rest parameter opts, block parameter blk",
        "BrokenEndpoint#optional: only keyword parameters can be declared; got optional positional parameter x",
        "BrokenEndpoint#no_output: missing Output (declare Output Schema, Output [Schema] or Output nil, status: 204)",
        "BrokenEndpoint#adapters: Output 200: String has no registered schema adapter",
        "BrokenEndpoint#adapters: Raises PlainError must be an Adornment::API::HTTPError subclass with a status, " \
        "or an exception class mapped with `from` or `ExceptionHandler`",
        a_string_matching(/registry_spec\.rb:\d+: ReservedFieldError field detail is reserved \(an HTTPError member or an Exception method\); rename it\z/),
        'error code "reserved_field" is used by ReservedFieldError, SameCodeError; give each its own code',
        "BrokenEndpoint#bad_status: Output status must be an Integer in 100..599, got 99",
        "BrokenEndpoint#header_types: header X-Sym type must be one of String, Integer, Float, got Symbol",
        "BrokenEndpoint#bad_extra: Operation extra: must be a Hash with String or Symbol keys, got \"x\"",
        a_string_matching(/BrokenEndpoint#bad_path: typed templates are not supported/),
        "BrokenEndpoint#hidden: must be a public method",
        "duplicate route GET /dup: BrokenEndpoint#dup_a, BrokenEndpoint#dup_b",
        "duplicate operationId \"dupA\": BrokenEndpoint#dup_a, Other::BrokenEndpoint#dup_a",
        "BrokenEndpoint defines initialize; endpoint classes are built by the framework",
        "EmptyEndpoint declares no routes",
        a_string_matching(/LeftoverEndpoint: 1 declaration\(s\) not attached/),
        "String is not an endpoint class (include Adornment::API::Endpoint)"
      )
      expect(problems.size).to eq(19)
    end

    it "reports lint findings (a bare Operation declares nothing)" do
      load File.expand_path("../fixtures/lint_endpoint.rb", __dir__)
      expect { build(R::LintFixtureEndpoint) }.not_to raise_error # lint defaults to strict, off here
      problems = registry_problems { build(R::LintFixtureEndpoint, lint: true) }
      expect(problems).to contain_exactly(a_string_matching(/lint_endpoint.rb:12: .*`Operation` alone is a constant read/))
    ensure
      if defined?(R::LintFixtureEndpoint)
        Adornment.unregister(R::LintFixtureEndpoint)
        R.send(:remove_const, :LintFixtureEndpoint)
      end
    end

    it "reports an app that mounts nothing, or nothing that lint could read" do
      stub_const("EmptyApp", Class.new(R::App))
      expect(registry_problems { EmptyApp.new }).to eq(["EmptyApp mounts no endpoints"])
      expect(registry_problems { build(String, lint: true) }).to eq(["String is not an endpoint class (include Adornment::API::Endpoint)"])
    end

    it "reports what Raises cannot name, and an error class that does not compile" do
      stub_const("DoubleError", Class.new(R::HTTPError[status: 409]))
      %i[a b].each do |name|
        DoubleError.Field(String, key: "same")
        DoubleError.attr_reader(name)
      end
      problems = registry_problems do
        build(endpoint do
          Get "/x"
          Output nil, status: 204
          Raises [R::HTTPError, "gone", DoubleError]
          define_method(:x) { nil }
        end)
      end
      must = "must be an Adornment::API::HTTPError subclass with a status, or an exception class mapped with `from` or `ExceptionHandler`"
      expect(problems).to contain_exactly("TestEndpoint#x: Raises Adornment::API::HTTPError #{must}", "TestEndpoint#x: Raises \"gone\" #{must}",
                                          'DoubleError: DoubleError: fields a, b are all written "same"')
    end

    it "reserves the OpenAPI and docs paths (unless they are turned off)" do
      out = self.out
      klass = endpoint do
        Get "/openapi.json"
        Output out
        define_method(:clash) { { v: 1 } }

        Get "/docs"
        Output out
        define_method(:docs) { { v: 1 } }
      end
      expect(registry_problems { build(klass) }).to contain_exactly(
        "TestEndpoint#clash: GET /openapi.json is reserved for the OpenAPI document; to serve it, set openapi_url: nil or another path",
        "TestEndpoint#docs: GET /docs is reserved for the docs page; to serve it, set docs_url: nil or another path"
      )
      expect(registry_problems { build(klass, docs_url: nil) })
        .to eq(["TestEndpoint#clash: GET /openapi.json is reserved for the OpenAPI document; to serve it, set openapi_url: nil or another path"])
      expect(registry_problems { build(klass, docs_url: "/swagger") }).to eq(registry_problems { build(klass, docs_url: nil) })
      expect(build(klass, openapi_url: nil).openapi).to be_nil
    end

    it "rejects Output with more than one schema" do
      # Ruby's own arity error, from Output#initialize
      expect { R::Output.new(1, 2) }.to raise_error(ArgumentError, /wrong number of arguments \(given 2, expected 1\)/)
    end

    it "freezes everything it builds" do
      out = self.out
      app = build(endpoint do
        Get "/x"
        Output out
        define_method(:x) { { v: 1 } }
      end, info: { title: "T", version: "1" })
      expect(app).to be_frozen
      expect(app.operations).to be_frozen.and all(be_frozen)
      expect(app.openapi).to be_frozen
      expect(R::Schema.adapters).to be_frozen
    end

    it "says what it built: the app's operations, each with its route, action and responses" do
      out = self.out
      stub_const("ItemsApp", app_class(endpoint("ItemsEndpoint") do
        Get "/items/{id}"
        Output out
        Output nil, status: 204
        Params id: Path[Integer]
        define_method(:show) { |id:| nil }
      end))
      app = ItemsApp.new
      operation = app.operations.first
      expect([app.inspect, operation.inspect]).to eq(["#<ItemsApp operations=1>", "#<Adornment::API::Handler GET /items/{id} => ItemsEndpoint#show>"])
      expect([operation.verb, operation.path, operation.outputs.keys]).to eq(["GET", "/items/{id}", [200, 204]])
    end

    # `declared_endpoints` is computed from adornment-core's weak discovery.
    it "lists endpoint classes that declare routes" do
      klass = endpoint("RecordedEndpoint") do
        Get "/x"
        define_method(:x) { 1 }
      end
      expect(R.declared_endpoints).to include(klass)
    ensure
      Adornment.unregister(klass) if klass
    end
  end
end
