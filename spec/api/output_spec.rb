# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module OutputSpec
  include Adornment::API::Parameters

  RSpec.describe "Output" do
    let(:item_out) { Models.build(id: Integer, name: String) }

    it "validates and filters the return value (undeclared keys are dropped)" do
      out = item_out
      app = build(endpoint do
        Get "/item"
        Output out
        define_method(:show) { { id: 1, name: "Lamp", secret: "x" } }
      end)
      expect(body_of(request(app, :get, "/item"))).to eq("id" => 1, "name" => "Lamp")
    end

    it "validates every element of Output [Schema] and accepts Data and Struct elements" do
      out = item_out
      row = Data.define(:id, :name)
      app = build(endpoint do
        Get "/items"
        Output [out]
        define_method(:index) { [row.new(id: 1, name: "a"), { id: 2, name: "b" }] }
      end)
      expect(body_of(request(app, :get, "/items"))).to eq([{ "id" => 1, "name" => "a" }, { "id" => 2, "name" => "b" }])
    end

    it "refuses what JSON cannot hold in an Any field, naming the operation, and writes what it can" do
      out = Models.build(v: R::Any)
      plain = Struct.new(:a)
      own = Class.new { def to_json(*) = '{"own":true}' }
      view = Class.new(SimpleDelegator) { def to_json(*) = '{"view":true}' }
      values = { "nan" => Float::NAN, "infinity" => [1, -Float::INFINITY], "binary" => "\xFF".b, "broken" => { a: ["\xFF"] }, "object" => Object.new,
                 "struct" => [[plain.new(1)]], "set" => Set[1],
                 "file" => { a: [Tempfile.new] }, "delegator" => SimpleDelegator.new(own.new),
                 "data" => { "a" => [1, "x", nil, true, 1.5], b: :c, 1 => 2 }, "time" => Time.utc(2026, 1, 2, 3, 4, 5), "big" => 2**80,
                 "ratio" => Rational(1, 2), "symbols" => [:sym],
                 "own" => own.new, "view" => view.new(plain.new(1)), "passed_on" => DelegateClass(own).new(own.new) }
      app = build(endpoint do
        Get "/v/{kind}"
        Output out
        Params kind: Path[String]
        define_method(:v) { |kind:| { v: values.fetch(kind) } }
      end)
      answers = values.keys.to_h do |kind|
        errors = StringIO.new
        response = request(app, :get, "/v/#{kind}", env: { "rack.errors" => errors })
        [kind, response.status == 200 ? response.body : [response.status, errors.string.lines.map(&:chomp)]]
      end
      refused = lambda do |why|
        [500, ["adornment-api: TestEndpoint#v: Adornment::API::ResponseValidationError: TestEndpoint#v (200) returned what JSON cannot hold: #{why}"]]
      end
      expect(answers).to eq(
        "nan" => refused.call("NaN, a number that is not finite"), "infinity" => refused.call("-Infinity, a number that is not finite"),
        "binary" => refused.call("a String that is not UTF-8 text (ASCII-8BIT, 1 bytes)"),
        "broken" => refused.call("a String that is not UTF-8 text (UTF-8, 1 bytes)"),
        "object" => refused.call("a Object, which has no JSON form"), "struct" => refused.call("a #{plain}, which has no JSON form"),
        "set" => refused.call("a Set, which has no JSON form"),
        "file" => refused.call("a Tempfile, which has no JSON form"), "delegator" => refused.call("a SimpleDelegator, which has no JSON form"),
        "data" => '{"v":{"a":[1,"x",null,true,1.5],"b":"c","1":2}}', "time" => '{"v":"2026-01-02T03:04:05Z"}',
        "big" => '{"v":1208925819614629174706176}', "ratio" => '{"v":"1/2"}', "symbols" => '{"v":["sym"]}', "own" => '{"v":{"own":true}}',
        "view" => '{"v":{"view":true}}', "passed_on" => '{"v":{"own":true}}'
      )
    end

    it "answers 500 (never 422) when the return value does not match" do
      out = item_out
      app = build(endpoint do
        Get "/item"
        Output out
        define_method(:show) { { id: "one" } }
      end)
      errors = StringIO.new
      response = request(app, :get, "/item", env: { "rack.errors" => errors })
      expect(response.status).to eq(500)
      expect(body_of(response)).to eq("code" => "internal_server_error", "message" => "Internal Server Error")
      expect(errors.string).to include("ResponseValidationError", "id Input should be a valid integer", "name Field required")
    end

    it "answers 500 for a return value of another kind: no object, no Array" do
      out = item_out
      app = build(endpoint do
        Get "/item"
        Output out
        define_method(:show) { "Lamp" }

        Get "/items"
        Output [out]
        define_method(:index) { { id: 1, name: "Lamp" } }
      end)
      logged = %w[/item /items].map do |path|
        errors = StringIO.new
        expect(request(app, :get, path, env: { "rack.errors" => errors }).status).to eq(500)
        errors.string
      end
      expect(logged).to match([/does not match its schema: \(root\) Input should be a valid dictionary/, /returned Hash, expected an Array$/])
    end

    describe "Output nil" do
      it "requires the action to return nil and sends no body" do
        app = build(endpoint do
          Delete "/items/{id}"
          Output nil, status: 204
          Params id: Path[Integer]
          define_method(:destroy) { |id:| id == 1 ? nil : { deleted: id } }
        end)
        ok = request(app, :delete, "/items/1")
        expect([ok.status, ok.body, ok.headers["content-type"]]).to eq([204, "", nil])
        expect(request(app, :delete, "/items/2").status).to eq(500)
      end
    end

    describe "several Outputs" do
      let(:app) do
        out = item_out
        build(endpoint do
          Post "/jobs"
          Output out
          Output nil, status: 202
          Params request: Request, response: Response
          define_method(:start) do |request:, response:|
            next({ id: 1, name: "done" }) if request.params["now"]

            response.status = 202
            nil
          end

          Post "/bad"
          Output out
          Params response: Response
          define_method(:bad) do |response:|
            response.status = 201
            { id: 1, name: "x" }
          end
        end)
      end

      it "uses the first Output's status by default and the schema of the status set on response" do
        now = request(app, :post, "/jobs?now=1")
        expect([now.status, body_of(now)]).to eq([200, { "id" => 1, "name" => "done" }])
        later = request(app, :post, "/jobs")
        expect([later.status, later.body]).to eq([202, ""])
      end

      it "rejects a status that no Output declares" do
        errors = StringIO.new
        expect(request(app, :post, "/bad", env: { "rack.errors" => errors }).status).to eq(500)
        expect(errors.string).to include("response.status = 201 is not declared in Output (200)")
      end
    end

    describe "Output AnyOf[A, B]" do
      it "renders with the first schema that accepts the value, and 500s when none does" do
        stub_const("CatOut", Models.build(kind: String, meows: Integer))
        stub_const("DogOut", Models.build(kind: String, barks: R::Boolean))
        app = build(endpoint do
          Get "/pets/{name}"
          Output R::AnyOf[CatOut, DogOut]
          Params name: Path[String]
          define_method(:show) do |name:|
            { "tom" => { kind: "cat", meows: 3 }, "rex" => { kind: "dog", barks: true } }.fetch(name, { kind: "fish" })
          end
        end)
        expect(body_of(request(app, :get, "/pets/tom"))).to eq("kind" => "cat", "meows" => 3)
        expect(body_of(request(app, :get, "/pets/rex"))).to eq("kind" => "dog", "barks" => true)
        errors = StringIO.new
        expect(request(app, :get, "/pets/nemo", env: { "rack.errors" => errors }).status).to eq(500)
        expect(errors.string).to include("none of 2 AnyOf schemas")
      end

      it "renders an instance as its own class, or the closest one listed, whatever the order" do
        animal = stub_const("Animal", Models.build(name: String))
        dog = stub_const("Dog", Class.new(Animal))
        dog.Field(Integer)
        dog.attr_reader(:barks)
        [[animal, dog], [dog, animal]].each do |members|
          app = build(endpoint do
            Get "/dog"
            Output R::AnyOf[*members]
            define_method(:show) { Dog.new(name: "Rex", barks: 3) }
          end)
          expect(body_of(request(app, :get, "/dog"))).to eq("name" => "Rex", "barks" => 3)
        end
      end

      it "is adornment-model's AnyOf, and takes schemas only" do
        expect(R::AnyOf).to equal(Adornment::Model::AnyOf)
        stub_const("CatOut", Models.build(kind: String, meows: Integer))
        stub_const("DogOut", Models.build(kind: String, barks: R::Boolean))
        klass = endpoint("KeywordEndpoint") do
          Get "/pets"
          Output R::AnyOf[CatOut, DogOut, in: %w[cat dog]]
          define_method(:index) { {} }
        end
        expect(registry_problems { build(klass) }).to eq(["KeywordEndpoint#index: AnyOf takes schemas only, got in:"])
      end
    end

    describe "Output File" do
      it "sends a String or a Rack body with the declared type" do
        path = __FILE__
        opened = []
        app = build(endpoint do
          Get "/report.csv"
          Output File, type: "text/csv"
          define_method(:report) { "a,b\n1,2\n" }

          Get "/source"
          Output File, type: "text/plain"
          define_method(:source) { File.open(path).tap { |file| opened << file } } # rubocop:disable Style/FileOpen -- the app closes it

          Get "/broken"
          Output File, type: "text/plain"
          define_method(:broken) { 42 }
        end)
        csv = request(app, :get, "/report.csv")
        expect([csv.status, csv.headers["content-type"], csv.body]).to eq([200, "text/csv", "a,b\n1,2\n"])
        expect(request(app, :get, "/source").body).to eq(File.read(path))
        expect(request(app, :get, "/broken", env: { "rack.errors" => StringIO.new }).status).to eq(500)
        expect(request(app, :head, "/source").body).to eq("")
        expect(opened.last).to be_closed # HEAD drops the body, so the app closes it
      end
    end

    describe "Output File: what is no body" do
      it "takes a String, an IO, a list of Strings or another Rack body, and refuses what only has each" do
        bodies = { "string" => "a", "list" => %w[a b], "io" => StringIO.new("ab"), "lines" => %w[a b].each, "empty" => [],
                   "hash" => { a: 1 }, "numbers" => [1, 2], "mixed" => ["a", 1], "range" => (1..3), "set" => Set["a"], "struct" => Struct.new(:a).new("a") }
        app = build(endpoint do
          Get "/file/{kind}"
          Output File, type: "text/plain"
          Params kind: Path[String]
          define_method(:file) { |kind:| bodies.fetch(kind) }
        end)
        answers = bodies.keys.to_h do |kind|
          errors = StringIO.new
          response = request(app, :get, "/file/#{kind}", env: { "rack.errors" => errors })
          [kind, [response.status, response.status == 200 ? response.body : errors.string[/must return a String, an IO or a Rack body of Strings, got .*/]]]
        end
        refused = -> (got) { [500, "must return a String, an IO or a Rack body of Strings, got #{got}"] }
        expect(answers).to eq(
          "string" => [200, "a"], "list" => [200, "ab"], "io" => [200, "ab"], "lines" => [200, "ab"], "empty" => [200, ""],
          "hash" => refused.call("Hash"), "numbers" => refused.call("an Array that holds other things"),
          "mixed" => refused.call("an Array that holds other things"), "range" => refused.call("Range"), "set" => refused.call("Set"),
          "struct" => refused.call(bodies["struct"].class.to_s)
        )
      end
    end

    describe "Output Redirect" do
      it "sends the returned URL as Location" do
        app = build(endpoint do
          Get "/old/{id}"
          Output R::Redirect, status: 301
          Params id: Path[Integer]
          define_method(:old) { |id:| id.zero? ? nil : "/new/#{id}" }
        end)
        moved = request(app, :get, "/old/7")
        expect([moved.status, moved.headers["location"], moved.body]).to eq([301, "/new/7", ""])
        expect(request(app, :get, "/old/0", env: { "rack.errors" => StringIO.new }).status).to eq(500)
      end
    end

    it "rejects outputs it cannot compile" do
      out = item_out
      klass = endpoint("BadOutputEndpoint") do
        Get "/a"
        Output out
        Output out
        define_method(:a) { {} }

        Get "/b"
        Output R::Redirect
        define_method(:b) { "/" }

        Get "/c"
        Output out, type: "text/csv"
        define_method(:c) { {} }

        Get "/d"
        Output File, type: "csv"
        define_method(:d) { "" }

        Get "/e"
        Output R::AnyOf[out]
        define_method(:e) { {} }

        Get "/f"
        Output out, status: 99
        define_method(:f) { {} }

        Get "/g"
        Output nil, status: 204, type: "application/json"
        define_method(:g) { nil }
      end
      expect(registry_problems { build(klass) }).to include(
        "BadOutputEndpoint#a: 2 Outputs declare status 200; declare one per status",
        "BadOutputEndpoint#b: Output Redirect needs a 3xx status, got 200",
        "BadOutputEndpoint#c: Output type: of a JSON body must be a JSON media type, got \"text/csv\"",
        "BadOutputEndpoint#g: Output type: applies to Output File and to JSON bodies, got it for nil",
        "BadOutputEndpoint#d: Output File type: must be a media type String, got \"csv\"",
        "BadOutputEndpoint#e: AnyOf takes at least two schemas",
        "BadOutputEndpoint#f: Output status must be an Integer in 100..599, got 99"
      )
      # rejected where it is declared, with Ruby's own message from Output#initialize
      expect { endpoint("MapEndpoint") { Output 200 => out } }
        .to raise_error(ArgumentError, /wrong number of arguments/)
    end

    it "rejects a list of several schemas, and an AnyOf with a member it cannot compile" do
      out = item_out
      klass = endpoint("BadMembersEndpoint") do
        Get "/a"
        Output [out, out]
        define_method(:a) { [] }

        Get "/b"
        Output R::AnyOf[out, String], selection: true
        define_method(:b) { {} }
      end
      expect(registry_problems { build(klass) }).to eq(
        ["BadMembersEndpoint#a: Output [Schema] takes exactly one schema",
         "BadMembersEndpoint#b: Output selection: applies to Output JSONAPI[...]",
         "BadMembersEndpoint#b: Output 200: String has no registered schema adapter"]
      )
    end

    describe "headers" do
      def app_for(strict: false, &body)
        out = item_out
        takes_response = body.parameters.any?
        klass = endpoint do
          Post "/items"
          Output out, headers: { "Location" => String, "X-Count" => Integer }, status: 201
          Params response: Response if takes_response
          define_method(:create, &body)
        end
        build(klass, strict: strict)
      end

      it "requires declared headers and stringifies typed values" do
        app = app_for do |response:|
          response.headers["Location"] = "/items/1"
          response.headers["X-Count"] = 3
          { id: 1, name: "a" }
        end
        response = request(app, :post, "/items")
        expect(response.status).to eq(201)
        expect(response.headers.to_h).to include("location" => "/items/1", "x-count" => "3")
      end

      it "answers 500 when a declared header is missing or has the wrong type" do
        missing = app_for { { id: 1, name: "a" } }
        wrong = app_for do |response:|
          response.headers["Location"] = "/items/1"
          response.headers["X-Count"] = "three"
          { id: 1, name: "a" }
        end
        expect([request(missing, :post, "/items").status, request(wrong, :post, "/items").status]).to eq([500, 500])
      end

      it "refuses a header value that would end its line: declared or not, an error's, a redirect's URL" do
        stub_const("Limited", Class.new(R::HTTPError[status: 429, headers: { "Retry-After" => String }]))
        out = item_out
        injected = "1\r\nSet-Cookie: admin=1"
        named = { "nul" => "a\0b" } # a request cannot carry a NUL in its query; an action can still produce one
        klass = endpoint do
          Get "/declared"
          Output out, headers: { "X-Next" => String }
          Params response: Response, value: Query[String]
          define_method(:declared) do |response:, value:|
            response.headers["X-Next"] = named.fetch(value, value)
            { id: 1, name: "a" }
          end

          Get "/undeclared"
          Output out
          Params response: Response, value: Query[String]
          define_method(:undeclared) do |response:, value:|
            response.headers["X-Debug"] = [named.fetch(value, value)]
            { id: 1, name: "a" }
          end

          Get "/limited"
          Output out
          Raises Limited
          Params value: Query[String]
          define_method(:limited) { |value:| raise Limited.new.with_headers("Retry-After" => named.fetch(value, value)) }

          Get "/moved"
          Output R::Redirect, status: 302
          Params value: Query[String]
          define_method(:moved) { |value:| named.fetch(value, value) }
        end
        app = build(klass)
        get = lambda do |path, value|
          errors = StringIO.new
          response = request(app, :get, path, env: { "QUERY_STRING" => "value=#{Rack::Utils.escape(value)}", "rack.errors" => errors })
          [response.status, response.headers.to_h.transform_keys(&:downcase).except("content-type", "content-length"),
           errors.string[/must not hold a line break or a NUL/]]
        end
        refused = [500, {}, "must not hold a line break or a NUL"]
        %w[/declared /undeclared /limited /moved].each do |path|
          expect(get.call(path, injected)).to eq(refused), path
          expect(get.call(path, "nul")).to eq(refused), path
          expect(get.call(path, "a\nb")).to eq(refused), path
        end
        expect(get.call("/declared", "/next?page=2")).to eq([200, { "x-next" => "/next?page=2" }, nil])
        expect(get.call("/limited", "30")).to eq([429, { "retry-after" => "30" }, nil])
        expect(get.call("/moved", "/new place")).to eq([302, { "location" => "/new place" }, nil])
        errors = StringIO.new
        request(app, :get, "/moved", env: { "QUERY_STRING" => "value=a%0Ab", "rack.errors" => errors })
        expect(errors.string.lines).to eq( # the log names the value as Ruby writes it: one line
          ["adornment-api: TestEndpoint#moved: Adornment::API::ResponseValidationError: TestEndpoint#moved (302) is declared `Output Redirect`: " \
           "the URL must not hold a line break or a NUL, got \"a\\nb\"\n"]
        )
      end

      it "takes several cookies, and refuses one that would end its line" do
        out = item_out
        app = build(endpoint do
          Get "/cookies"
          Output out
          Params response: Response, value: Query[String]
          define_method(:cookies) do |response:, value:|
            response.set_cookie("theme", "dark")
            response.set_cookie("seen", "1")
            if value != "-" # one more, as the installed Rack keeps them: a line each (Rack 2) or a list
              cookies = [*response.headers["Set-Cookie"], value]
              response.headers["Set-Cookie"] = Rack.release < "3" ? cookies.join("\n") : cookies
            end
            { id: 1, name: "a" }
          end
        end)
        get = lambda do |value|
          response = request(app, :get, "/cookies", env: { "QUERY_STRING" => "value=#{Rack::Utils.escape(value)}", "rack.errors" => StringIO.new })
          [response.status, Array(response.headers.to_h.transform_keys(&:downcase)["set-cookie"]).flat_map { |line| line.split("\n") }.map { |c| c[/\A[^;]*/] }]
        end
        expect(get.call("-")).to eq([200, %w[theme=dark seen=1]])
        expect(get.call("a=b")).to eq([200, %w[theme=dark seen=1 a=b]])
        expect(get.call("a=b\r\nX-Admin: 1")).to eq([500, []])
        expect(get.call("a=b\rX-Admin: 1")).to eq([500, []])
      end

      it "reports a headers: that is no Hash of header names with its place" do
        out = item_out
        problems = [["X-Total"], "X-Total", nil, { 1 => String }, { "X Total" => String }, { "X\r\nSet-Cookie" => String }].map do |headers|
          registry_problems do
            build(endpoint("HeadersEndpoint") do
              Get "/a"
              Output out, headers: headers
              define_method(:a) { {} }
            end)
          end
        end
        expect(problems).to eq(
          [['HeadersEndpoint#a: Output headers: must be a Hash of name => type ("X-Total" => Integer), got ["X-Total"]'],
           ['HeadersEndpoint#a: Output headers: must be a Hash of name => type ("X-Total" => Integer), got "X-Total"'],
           ['HeadersEndpoint#a: Output headers: must be a Hash of name => type ("X-Total" => Integer), got nil'],
           ["HeadersEndpoint#a: header name 1 must be a String of the characters HTTP allows in a header name"],
           ['HeadersEndpoint#a: header name "X Total" must be a String of the characters HTTP allows in a header name'],
           ['HeadersEndpoint#a: header name "X\r\nSet-Cookie" must be a String of the characters HTTP allows in a header name']]
        )
      end

      it "warns about undeclared headers, and raises in strict mode" do
        body = proc do |response:|
          response.headers["Location"] = "/items/1"
          response.headers["X-Count"] = 1
          response.headers["X-Debug"] = "1"
          response.set_cookie("seen", "1")
          { id: 1, name: "a" }
        end
        errors = StringIO.new
        lenient = request(app_for(&body), :post, "/items", env: { "rack.errors" => errors })
        expect(lenient.status).to eq(201)
        expect(errors.string).to include("undeclared header(s) x-debug")
        expect { request(app_for(strict: true, &body), :post, "/items") }.to raise_error(R::UndeclaredHeaderError, /x-debug/)
      end
    end
  end
end
