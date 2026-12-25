# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module AroundSpec
  include Adornment::API::Parameters

  # `Around()` above a method of a dependency class: the rest of the request runs inside its yield.
  RSpec.describe "Around() in a dependency class" do
    let(:log) { [] }
    let(:out) { Models.build(v: ANY) }

    def dependency(name = nil, &body)
      klass = Class.new
      stub_const(name, klass) if name
      klass.include(R::Deps[])
      klass.class_eval(&body)
      klass
    end

    # A dependency that logs when it is opened, and whether it is closed or gets an error.
    def around(name, &body)
      log = self.log
      dependency(name) do
        class_eval(&body) if body
        Around()
        define_method(:run) do |&rest|
          log << "#{name} opens"
          rest.call
          log << "#{name} closes"
        rescue StandardError => e
          log << "#{name} gets #{e.class.name}"
          raise
        end
      end
    end

    # The status of `GET /x` for an action with this body, and what the log then holds.
    def get(app, path = "/x", **env)
      log.clear
      response = request(app, :get, path, env: env)
      @errors = response.errors
      [response.status, log.dup]
    end

    # `GET /x` with the parameters and the body of the action.
    def action(name = "TestEndpoint", params: {}, dependencies: [], raises: [], &body)
      out = self.out
      endpoint(name) do
        Get "/x"
        Output out
        Raises(*raises) unless raises.empty?
        Operation(dependencies: dependencies)
        Params(**params) unless params.empty?
        define_method(:x, &body)
      end
    end

    before { stub_const("Taken", Class.new(R::HTTPError[status: 409])) }

    describe "a request" do
      it "runs what depends on it and the action inside the method, and is answered after it returns" do
        log = self.log
        around("Transaction") { define_method(:initialize) { log << "Transaction is built" } }
        dependency("Items") do
          Params tx: Dep[Transaction]
          define_method(:initialize) { |tx:| log << "Items gets a #{tx.class}" }
        end
        app = build(action(params: { items: Dep[Items], tx: Dep[Transaction] }) do |items:, tx:|
          log << "action"
          { v: [items.class.name, tx.class.name] }
        end)
        expect(get(app)).to eq([200, ["Transaction is built", "Transaction opens", "Items gets a Transaction", "action", "Transaction closes"]])
        expect(body_of(request(app, :get, "/x"))).to eq("v" => %w[Items Transaction])
      end

      it "gives the method every error of what runs inside: raised, unexpected, an output that does not fit, the action's 422" do
        around("Transaction")
        stub_const("Out", Models.build(v: Integer))
        klass = endpoint do
          { "/raised" => -> { raise Taken }, "/unexpected" => -> { raise KeyError, "boom" }, "/output" => -> { { v: "x" } } }.each do |path, body|
            Get path
            Output Out
            Operation dependencies: [Transaction]
            Raises Taken
            define_method(path.delete("/"), &body)
          end
          Get "/read"
          Output Out
          Operation dependencies: [Transaction]
          Params n: Query[Integer]
          define_method(:read) { |n:| { v: n } }
        end
        app = build(klass)
        { "/raised" => [409, "Taken"], "/unexpected" => [500, "KeyError"], "/output" => [500, "Adornment::API::ResponseValidationError"],
          "/read?n=x" => [422, "Adornment::API::RequestValidationError"] }.each do |path, (status, error)|
          expect(get(app, path)).to eq([status, ["Transaction opens", "Transaction gets #{error}"]]), path
        end
        expect(get(app, "/read?n=1")).to eq([200, ["Transaction opens", "Transaction closes"]])
      end

      it "gives it the error of a dependency built inside, and opens nothing after that one" do
        around("Outer")
        dependency("Broken") { def initialize = raise(Taken) }
        around("Inner")
        app = build(action(dependencies: [Outer, Broken, Inner], raises: [Taken]) { { v: 1 } })
        expect(get(app)).to eq([409, ["Outer opens", "Outer gets Taken"]])
      end

      it "is not opened, nor built, for a 401 or for an error in the dependencies' parameters" do
        log = self.log
        stub_const("KEY", R::Security::APIKeyHeader.new(name: "X-Key"))
        around("Transaction") do
          Params key: Security[KEY], n: Query[Integer]
          define_method(:initialize) { |key:, n:| log << "built with #{key} and #{n}" }
        end
        app = build(action(params: { _tx: Dep[Transaction], limit: Query[Integer, default: 1] }) { |_tx:, limit:| { v: limit } })
        expect(get(app, "/x?n=1")).to eq([401, []])
        expect(get(app, "/x?n=x", "HTTP_X_KEY" => "k")).to eq([422, []])
        expect(body_of(request(app, :get, "/x?n=x&limit=x", env: { "HTTP_X_KEY" => "k" }))["detail"].map { |d| d["loc"] })
          .to eq([%w[query n], %w[query limit]])
        expect(get(app, "/x?n=1", "HTTP_X_KEY" => "k")).to eq([200, ["built with k and 1", "Transaction opens", "Transaction closes"]])
      end

      it "answers with what the method raises after the action: the response is not sent yet" do
        body = StringIO.new("text")
        dependency("Commit") do
          Around()
          def run
            yield
            raise IOError, "commit failed"
          end
        end
        stub_const("Unavailable", Class.new(R::HTTPError[status: 503]) { from(IOError) { {} } })
        download = endpoint do
          Get "/x"
          Output File, type: "text/plain"
          Operation dependencies: [Commit]
          define_method(:x) { body }
        end
        expect(get(build(download))).to eq([500, []])
        expect(@errors).to include("IOError: commit failed")
        expect(body).to be_closed
        mapped = build(action(dependencies: [Commit], raises: [Unavailable]) { { v: 1 } })
        expect(get(mapped)).to eq([503, []])
      end

      it "returns nil from the yield and does not use what the method returns" do
        dependency("Quiet") do
          attr_reader :yielded

          Around()
          private def run # rubocop:disable Style/AccessModifierDeclarations -- a private one works too
            @yielded = [yield]
            :ignored
          end
        end
        quiet = nil
        app = build(action(params: { q: Dep[Quiet] }) do |q:|
          quiet = q
          { v: 1 }
        end)
        expect(body_of(request(app, :get, "/x"))).to eq("v" => 1)
        expect(quiet.yielded).to eq([nil])
      end

      it "sends what is set on the Response before the method returns to it, and refuses a change after the yield" do
        dependency("Timer") do
          attr_reader :response

          Params response: Response, late: Query[String, default: ""]
          def initialize(response:, late:)
            @response = response
            @late = late
          end

          Around()
          def run
            response.headers["X-Before"] = "1"
            yield
            { "header" => -> { response.headers["X-Late"] = "1" }, "cookie" => -> { response.set_cookie("a", "b") },
              "status" => -> { response.status = 202 } }[@late]&.call
          end
        end
        out = self.out
        app = build(endpoint do
          Get "/x"
          Output out, headers: { "X-Before" => String }
          Output out, status: 202, headers: { "X-Before" => String }
          Operation dependencies: [Timer]
          define_method(:x) { { v: 1 } }
        end)
        answer = request(app, :get, "/x")
        expect([answer.status, answer.headers["x-before"]]).to eq([200, "1"])
        %w[header cookie status].each do |late|
          expect(get(app, "/x?late=#{late}").first).to eq(500), late
          expect(@errors).to include("FrozenError")
        end
        middleware = -> (env) { app.call(env).tap { |_, headers, _| headers["x-later"] = "1" } }
        expect(request(middleware, :get, "/x").headers).to include("x-before" => "1", "x-later" => "1")
      end

      it "sends a streamed body after the method returned" do
        log = self.log
        around("Transaction")
        app = build(endpoint do
          Get "/x"
          Output File, type: "text/plain"
          Operation dependencies: [Transaction]
          define_method(:x) { Enumerator.new { |y| y << log.last } }
        end)
        expect(request(app, :get, "/x").body).to eq("Transaction closes")
      end
    end

    describe "several" do
      it "open in the order they are declared, each after its own dependencies, and close in reverse" do
        %w[Timer Pool].each { |name| around(name) }
        around("Transaction") do
          Params pool: Dep[Pool]
          def initialize(pool:) = pool
        end
        app = build(action(dependencies: [Timer], params: { _tx: Dep[Transaction] }) { |_tx:| { v: 1 } })
        expect(get(app)).to eq([200, ["Timer opens", "Pool opens", "Transaction opens", "Transaction closes", "Pool closes", "Timer closes"]])
      end

      it "open when it is their turn: a dependency declared before is built before, one declared after is built inside" do
        log = self.log
        %w[First Second].each { |name| dependency(name) { define_method(:initialize) { log << "#{name} is built" } } }
        around("Transaction")
        dependency("Items") do
          Params first: Dep[First], tx: Dep[Transaction], second: Dep[Second]
          define_method(:initialize) { |first:, tx:, second:| log << "Items is built" }
        end
        app = build(action(params: { _items: Dep[Items] }) { |_items:| { v: 1 } })
        expect(get(app)).to eq([200, ["First is built", "Transaction opens", "Second is built", "Items is built", "Transaction closes"]])
      end

      it "leave what is built in the order it is declared, cache: false or not: a guard comes before what it guards" do
        log = self.log
        around("Transaction")
        dependency("Guard") do
          Raises Taken
          Params request: Request
          define_method(:initialize) { |request:| log << "Guard" and (request.get_header("HTTP_X_KEY") || raise(Taken)) }
        end
        dependency("Reserve") { define_method(:initialize) { log << "Reserve" } }
        dependency("Checkout") do
          Params guard: Dep[Guard, cache: false], reserve: Dep[Reserve], again: Dep[Guard, cache: false]
          define_method(:initialize) { |guard:, reserve:, again:| log << "Checkout has #{[guard, again].uniq.size} guards" }
        end
        [[], [Transaction]].each do |dependencies|
          app = build(action(dependencies: dependencies, params: { _c: Dep[Checkout] }) { |_c:| { v: 1 } })
          expect(get(app).then { |status, built| [status, built.grep_v(/Transaction/)] }).to eq([409, ["Guard"]])
          expect(get(app, "HTTP_X_KEY" => "k").then { |status, built| [status, built.grep_v(/Transaction/)] })
            .to eq([200, ["Guard", "Reserve", "Guard", "Checkout has 2 guards"]])
        end
      end

      it "open once for a dependency two others share, their own cache: false one too" do
        around("Transaction")
        dependency("Shared") do
          Params tx: Dep[Transaction, cache: false]
          def initialize(tx:) = tx
        end
        around("Lock") do
          Params shared: Dep[Shared]
          def initialize(shared:) = shared
        end
        app = build(action(params: { _shared: Dep[Shared], _lock: Dep[Lock] }) { |_shared:, _lock:| { v: 1 } })
        expect(get(app)).to eq([200, ["Transaction opens", "Lock opens", "Lock closes", "Transaction closes"]])
      end

      it "are one per request, shared; cache: false opens one of its own" do
        around("Transaction")
        dependency("Items") do
          attr_reader :tx

          Params tx: Dep[Transaction]
          def initialize(tx:) = (@tx = tx)
        end
        app = build(action(dependencies: [Transaction],
                           params: { items: Dep[Items], tx: Dep[Transaction], own: Dep[Transaction, cache: false],
                                     fresh: Dep[Items, cache: false] }) do |items:, tx:, own:, fresh:|
          { v: [items.tx.equal?(tx), fresh.tx.equal?(tx), own.equal?(tx), fresh.equal?(items)] }
        end)
        expect(get(app)).to eq([200, ["Transaction opens", "Transaction opens", "Transaction closes", "Transaction closes"]])
        expect(body_of(request(app, :get, "/x"))).to eq("v" => [true, true, false, false])
      end
    end

    it "is neither built nor opened when the class is stubbed" do
      around("Transaction")
      klass = action(params: { tx: Dep[Transaction] }) { |tx:| { v: tx } }
      app = build(klass, stub: { Transaction => "a stub" })
      expect(get(app)).to eq([200, []])
      expect(body_of(request(app, :get, "/x"))).to eq("v" => "a stub")
    end

    it "is inherited, and a subclass may replace the method" do
      around("Transaction")
      log = self.log
      stub_const("Nested", Class.new(Transaction))
      stub_const("Logged", Class.new(Transaction) do
        Around()
        define_method(:run) { |&rest| super(&rest).tap { log << "Logged" } }
      end)
      app = build(action(dependencies: [Nested, Logged]) { { v: 1 } })
      expect(get(app)).to eq([200, ["Transaction opens", "Transaction opens", "Transaction closes", "Logged", "Transaction closes"]])
    end

    it "documents the Raises above the method on every operation that opens it, directly or not" do
      dependency("Slot") do
        Raises Taken
        Around()
        def hold = raise(Taken)
      end
      dependency("Items") do
        Params slot: Dep[Slot]
        def initialize(slot:) = slot
      end
      app = build(action("Direct", dependencies: [Slot]) { { v: 1 } })
      expect(app.openapi.dig("paths", "/x", "get", "responses").keys).to eq(%w[200 409 500])
      app = build(action("Through", params: { _items: Dep[Items] }) { |_items:| { v: 1 } })
      expect(app.openapi.dig("paths", "/x", "get", "responses").keys).to eq(%w[200 409 500])
      expect(get(app)).to eq([409, []])
      expect(@errors).to eq("") # a declared error: no warning
    end

    describe "a method that does not run the request once" do
      { "that does not yield" => [proc { def run = nil }, 0, "Wrong#run did not yield: the action did not run"],
        "that yields twice" => [proc { def run = [yield, yield] }, 1, "Wrong#run yielded twice: the action runs once"],
        "that keeps an error" => [proc { def run = yield rescue nil }, 1, "Wrong#run did not raise again what it rescued: #<KeyError: lost>"] } # rubocop:disable Style/RescueModifier
        .each do |what, (body, runs, message)|
        it "is a 500 with a line in the log, and raises in strict mode: one #{what}" do
          dependency("Wrong") do
            Around()
            class_eval(&body)
          end
          ran = 0
          klass = action(dependencies: [Wrong]) do
            ran += 1
            raise KeyError, "lost" if what.include?("keeps")

            { v: 1 }
          end
          expect(get(build(klass)).first).to eq(500)
          expect(ran).to eq(runs)
          expect(@errors.delete('"')) # Ruby 3.4 quotes the message in inspect
            .to include("adornment-api: TestEndpoint#x: Adornment::API::Error: #{message}")
          expect { get(build(klass, strict: true)) }.to raise_error(R::Error, /\AWrong#run /)
        end
      end
    end

    it "keeps what a client sent out of the log, when a method keeps the 422 of the action" do
      dependency("Quiet") do
        Around()
        def run = yield rescue nil # rubocop:disable Style/RescueModifier
      end
      app = build(action(params: { _q: Dep[Quiet], pin: Query[String, max_length: 4] }) { |_q:, pin:| { v: pin } })
      expect(get(app, "/x?pin=123456").first).to eq(500)
      expect(@errors).to include("Quiet#run did not raise again what it rescued: Adornment::API::RequestValidationError")
      expect(@errors).not_to include("123456")
    end

    describe "at boot" do
      it "refuses a method that replaces an annotated one and has no Around() itself: nothing would run it" do
        around("Transaction")
        stub_const("Overridden", Class.new(Transaction) { define_method(:run) { |&rest| super(&rest) } })
        stub_const("Hidden", Class.new(Transaction) { private :run })
        stub_const("Traced", Class.new(Transaction) { prepend(Module.new { define_method(:run) { |&rest| super(&rest) } }) })
        expect(registry_problems { build(action(dependencies: [Overridden, Hidden, Traced]) { { v: 1 } }) })
          .to match_array(%w[Overridden Hidden Traced].map do |name|
            "#{name}#run replaces a method with an Around() and has none, so nothing would run it: write Around() above it too"
          end)
      end

      it "takes a module that is prepended with an Around() of its own" do
        around("Transaction")
        log = self.log
        stub_const("Traced", Class.new(Transaction) do
          prepend(Module.new do
            include Adornment[R::Around]

            Around()
            define_method(:run) { |&rest| super(&rest).tap { log << "traced" } }
          end)
        end)
        expect(get(build(action(dependencies: [Traced]) { { v: 1 } }))).to eq([200, ["Transaction opens", "Transaction closes", "traced"]])
      end

      it "refuses a method with parameters, and initialize, where it is written" do
        expect { dependency("A") { Around(); def run(connection) = yield(connection) } }
          .to raise_error(Adornment::DefinitionError,
                          /A#run: an Around method takes no parameters \(declare them with Params above def initialize\), got \[\[:req, :connection\]\]/)
        expect { dependency("B") { Around(); def initialize = yield } }
          .to raise_error(Adornment::DefinitionError, /B#initialize: Around goes above a method that yields, not above initialize/)
        expect { dependency("C") { Around(); def self.run = yield } }
          .to raise_error(Adornment::DefinitionError, /C\.run: Around goes above an instance method, not above a class method/)
      end

      it "takes a block parameter" do
        log = self.log
        dependency("Explicit") do
          Around()
          define_method(:run) { |&rest| [1].each(&rest).tap { log << "closed" } }
        end
        expect(get(build(action(dependencies: [Explicit]) { { v: 1 } }))).to eq([200, ["closed"]])
      end

      it "reports a second method in the class, with the other problems" do
        dependency("Two") do
          Around()
          def lock = yield

          Around()
          def run = yield

          Raises Taken
          def other = nil
        end
        expect(registry_problems { build(action(dependencies: [Two]) { { v: 1 } }) })
          .to contain_exactly("Two: Around() above lock and run: a dependency class has one",
                              "Two#other: Raises in a dependency class goes above def initialize or its Around() method")
      end

      it "is for dependency classes only" do
        expect { endpoint { Around() } }.to raise_error(NoMethodError, /Around/)
      end
    end
  end
end
