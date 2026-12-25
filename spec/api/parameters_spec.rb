# frozen_string_literal: true

# Parameters are declared with one `Params` mapping above the method; the method's own Ruby
# defaults are opaque. Block-bodied endpoints below resolve constants lexically, so the examples
# live in a module that includes the markers (a keyword `class` body sees them through Endpoint).
module ParametersSpec
  include Adornment::API::Parameters

  RSpec.describe "parameters" do
    let(:echo) { Models.build(got: ANY) }

    before do
      stub_const("ItemIn", Models.build(name: String, price: Float, tags: Models.opt(R::List[String])))
      stub_const("MetaIn", Models.build(note: String))
      stub_const("FiltersIn", Models.build(limit: Models.opt(Integer), q: Models.opt(String), ids: Models.opt(R::List[Integer])))
      stub_const("TraceIn", Models.build(x_request_id: String, x_span: Models.opt(Integer)))
      stub_const("PrefsIn", Models.build(theme: String))
      stub_const("FormIn", Models.build(n: Integer, label: Models.opt(String)))
    end

    def app_for(**options, &)
      build(endpoint(&), **options)
    end

    def details(response) = body_of(response)["detail"]

    # A model of exact types.
    def strict(**fields)
      Class.new { include Adornment::Model[mode: :strict] }.tap do |klass|
        fields.each do |name, type|
          klass.Field(type)
          klass.attr_reader(name)
        end
      end
    end

    def form(body) = { input: body, "CONTENT_TYPE" => "application/x-www-form-urlencoded" }

    it "reads every source and passes each declared keyword" do
      out = echo
      app = app_for do
        Post "/lists/{list_id}/items"
        Output out
        Params item: Body[ItemIn], list_id: Path[Integer], limit: Query[Integer, default: 10],
               page: Query[Integer, alias: "p"], trace: Header[String, alias: "X-Trace"],
               lang: Header[String, default: "en"], sid: Cookie[Optional[String], default: nil]
        define_method(:create) do |item:, list_id:, limit:, page:, trace:, lang:, sid:|
          { got: [list_id, item, limit, page, trace, lang, sid] }
        end
      end

      env = { "HTTP_X_TRACE" => "t1", "HTTP_COOKIE" => "sid=abc" }
      response = request(app, :post, "/lists/3/items?p=2", env: env, json: { name: "Lamp", price: 12.5 })
      expect(response.status).to eq(200)
      expect(body_of(response)).to eq("got" => [3, { "name" => "Lamp", "price" => 12.5, "tags" => nil }, 10, 2, "t1", "en", "abc"])
      # A JSON body is validated by the model's own (lax) rules, and this model forbids unknown keys
      invalid = request(app, :post, "/lists/3/items?p=2", env: env, json: { name: "Lamp", price: "cheap", extra: 1 })
      expect(details(invalid).map { |d| [d["loc"], d["type"]] }).to eq([[%w[body price], "float_parsing"], [%w[body extra], "extra_forbidden"]])
    end

    describe "defaults and requiredness" do
      before { load fixture("declared_endpoint.rb") }

      after do
        Adornment.unregister(DeclaredEndpoint)
        Object.send(:remove_const, :DeclaredEndpoint)
        Object.send(:remove_const, :DeclaredOut)
      end

      it "takes requiredness and defaults from the annotation only, never from the Ruby signature" do
        app = build(DeclaredEndpoint)
        expect(details(request(app, :get, "/items/5"))).to eq([{ "loc" => %w[query page], "msg" => "Field required", "type" => "missing" }])
        # verbose: annotation default false (Ruby's is true); page: required (Ruby's default is 99)
        expect(body_of(request(app, :get, "/items/5?page=2"))).to eq("got" => [5, false, 2])
        parameters = app.openapi.dig("paths", "/items/{id}", "get", "parameters")
        expect(parameters.map { |p| [p["name"], p["required"], p["schema"]["default"]] })
          .to eq([["id", true, nil], ["verbose", false, false], ["page", true, nil]])
      end

      it "leaves direct Ruby calls to Ruby's own defaults" do
        expect(DeclaredEndpoint.allocate.show).to eq(got: [0, true, 99])
        expect(DeclaredEndpoint.allocate.show(id: 1, page: 3)).to eq(got: [1, true, 3])
      end
    end

    it "never executes signature default expressions, at build time or per request" do
      out = echo
      app = app_for do
        Get "/x/{id}"
        Output out
        Params id: Path[Integer], page: Query[Integer, default: 1]
        def x(id: raise("id evaluated"), page: raise("page evaluated")) = { got: [id, page] }
      end
      expect(body_of(request(app, :get, "/x/4"))).to eq("got" => [4, 1])
      expect(app.openapi.dig("paths", "/x/{id}", "get", "parameters", 0, "required")).to be(true)
    end

    it "copies and deep-freezes defaults once and shares them across requests" do
      tags = [+"a", { nested: [+"b"] }]
      seen = []
      app = app_for do
        Get "/x"
        Output nil, status: 204
        Params tags: Query[List[ANY], default: tags]
        define_method(:x) do |tags:|
          seen << tags
          nil
        end
      end
      2.times { request(app, :get, "/x") }
      expect(seen.first).to equal(seen.last)
      expect(seen.first).to eq(["a", { nested: ["b"] }]).and be_frozen
      expect(seen.first[1][:nested].first).to be_frozen
      expect(tags).not_to be_frozen # the declaration copied it
      expect(tags.first).not_to be_frozen
    end

    it "rejects defaults that cannot be made shareable, where Params is written" do
      lock = Mutex.new
      expect { endpoint { Params x: Query[Any, default: lock] } }
        .to raise_error(ArgumentError, /Query\[\.\.\.\] default: .* cannot be copied into a frozen, shareable value/)
      query = Query # a class body's self is shareable; the captured Mutex is not
      expect { Class.new { query[String, default: -> { lock }] } }
        .to raise_error(ArgumentError, /cannot be made a frozen, shareable value .*a factory may only refer to shareable values/)
      expect { Query[String, default: -> { 1 }] } # self is this example
        .to raise_error(ArgumentError, /write the factory in a class or module body: its self \(.*\) cannot be shared/)
      expect { Query[Float, default: Process.method(:clock_gettime).to_proc] } # needs arguments nobody gives
        .to raise_error(Adornment::Model::DefinitionError, /default: a factory takes no arguments/)
      expect { Query[String, default: "a".method(:upcase).to_proc >> :to_s.to_proc] } # nor does a composed Proc say it needs none
        .to raise_error(Adornment::Model::DefinitionError, /default: a factory takes no arguments/)
    end

    it "calls a default factory written in the class body for each request that omits the value" do
      out = echo
      app = app_for do
        Get "/x"
        Output out
        Params ids: Query[List[Integer], default: -> { [1] }]
        def x(ids:) = { got: ids }
      end
      expect(body_of(request(app, :get, "/x"))).to eq("got" => [1])
      expect(body_of(request(app, :get, "/x?ids=2"))).to eq("got" => [2])
    end

    it "keeps omission, explicit null and empty strings apart" do
      out = echo
      app = app_for do
        Get "/q"
        Output out
        Params q: Query[Optional[String], default: nil], trace: Header[Optional[String], alias: "X-Trace-ID", default: nil]
        define_method(:q) { |q:, trace:| { got: [q, trace] } }

        Post "/preview"
        Output out
        Params item: Body[Optional[ItemIn], default: nil]
        define_method(:preview) { |item:| { got: item } }

        Post "/plain"
        Output out
        Params item: Body[ItemIn, default: ItemIn.new(name: "Book", price: 1.5, tags: nil)]
        define_method(:plain) { |item:| { got: item } }
      end
      expect(body_of(request(app, :get, "/q"))).to eq("got" => [nil, nil])
      expect(body_of(request(app, :get, "/q?q="))).to eq("got" => ["", nil])
      expect(body_of(request(app, :get, "/q?q"))).to eq("got" => ["", nil])
      expect(body_of(request(app, :get, "/q", env: { "HTTP_X_TRACE_ID" => "t" }))).to eq("got" => [nil, "t"])

      expect(body_of(request(app, :post, "/preview"))).to eq("got" => nil)                 # absent body: the default
      expect(body_of(request(app, :post, "/preview", json: "null"))).to eq("got" => nil)   # explicit null: Nilable
      expect(details(request(app, :post, "/preview", json: "{x")).first["type"]).to eq("json_invalid")
      expect(body_of(request(app, :post, "/plain"))).to eq("got" => { "name" => "Book", "price" => 1.5, "tags" => nil }) # the default
      expect(details(request(app, :post, "/plain", json: "null")).first["type"]).to eq("model_attributes_type")
    end

    describe "Query" do
      it "gives lists every value in wire order (also key[]), scalars the last one" do
        out = echo
        app = app_for do
          Get "/x"
          Output out
          Params ids: Query[List[Integer]], one: Query[Integer, default: 0], tags: Query[List[String], alias: "tag", default: []]
          define_method(:x) { |ids:, one:, tags:| { got: [ids, one, tags] } }
        end
        expect(body_of(request(app, :get, "/x?ids=3&ids=1&one=3&one=4&tag=b&tag=a"))).to eq("got" => [[3, 1], 4, %w[b a]])
        expect(body_of(request(app, :get, "/x?ids[]=5&ids[]=6"))).to eq("got" => [[5, 6], 0, []])
        expect(details(request(app, :get, "/x?ids=1&ids=a"))).to eq([
                                                                      { "loc" => ["query", "ids", 1], "msg" => "Input should be a valid integer, unable to parse string as an integer", "type" => "int_parsing" }
                                                                    ])
      end

      it "expands a query model into its fields; the model's adapter decides about other keys" do
        out = echo
        app = app_for do
          Get "/open"
          Output out
          Params filters: Query[FiltersIn], page: Query[Integer, default: 1]
          define_method(:open) { |filters:, page:| { got: [filters, page] } }
        end
        expect(body_of(request(app, :get, "/open?limit=5&ids=1&ids=2&page=3"))).to eq("got" => [{ "limit" => 5, "q" => nil, "ids" => [1, 2] }, 3])
        # names no parameter reads go to the model, whose policy decides: Models.build forbids them
        expect(details(request(app, :get, "/open?limit=5&junk=1&page=3"))).to eq([
          { "loc" => %w[query junk], "msg" => "Extra inputs are not permitted", "type" => "extra_forbidden", "input" => "1" }
        ].map { |d| d.except("input") })
        expect(details(request(app, :get, "/open?limit=x"))).to eq([
                                                                     { "loc" => %w[query limit], "msg" => "Input should be a valid integer, unable to parse string as an integer", "type" => "int_parsing" }
                                                                   ])
      end
    end

    describe "Query[Model] with a field that is an object" do
      let(:app) do
        stub_const("NameFilter", Models.build(like: String))
        stub_const("SearchIn", Models.build(name: Models.opt(NameFilter)))
        out = echo
        app_for(error_renderer: :json_api) do
          Get "/search"
          Output out
          Params search: Query[SearchIn]
          define_method(:search) { |search:| { got: search.to_h } }
        end
      end

      def errors_of(path) = body_of(request(app, :get, path))["errors"].map { |error| [error["detail"], error["source"], error["meta"]] }

      it "reads the object from bracketed names" do
        expect(body_of(request(app, :get, "/search?name[like]=an"))).to eq("got" => { "name" => { "like" => "an" } })
      end

      it "refuses a name that is both a value and an object" do
        expect(errors_of("/search?name=1&name[like]=an"))
          .to match([[a_string_starting_with("Malformed query string: "), nil, { "type" => "query_invalid" }]])
      end

      it "gives the names it does not declare to the model, one without a value as an empty text" do
        extra = "Extra inputs are not permitted"
        expect(errors_of("/search?name[like]=an&x=1&x&y"))
          .to eq([[extra, { "parameter" => "x" }, { "type" => "extra_forbidden" }], # a list is not echoed
                  [extra, { "parameter" => "y" }, { "type" => "extra_forbidden", "input" => "" }]])
      end
    end

    describe "nilable list fields of flattened models" do
      before { stub_const("TagsIn", Models.build(tags: R::Optional[R::List[String]], name: String)) }

      let(:app) do
        out = echo
        app_for do
          Get "/q"
          Output out
          Params filters: Query[TagsIn]
          define_method(:q) { |filters:| { got: filters } }

          Post "/f"
          Output out
          Params data: Form[TagsIn]
          define_method(:f) { |data:| { got: data } }

          Get "/h"
          Output out
          Params trace: Header[TagsIn]
          define_method(:h) { |trace:| { got: trace } }
        end
      end

      it "keeps every repeated query value in wire order, also key[], scalars the last one" do
        expect(body_of(request(app, :get, "/q?tags=b&name=x&tags=a"))).to eq("got" => { "tags" => %w[b a], "name" => "x" })
        expect(body_of(request(app, :get, "/q?tags[]=a&tags[]=b&name=x"))).to eq("got" => { "tags" => %w[a b], "name" => "x" })
        expect(body_of(request(app, :get, "/q?tags=a&name=x"))).to eq("got" => { "tags" => %w[a], "name" => "x" })
        expect(body_of(request(app, :get, "/q?tags=a&name=x&name=y"))).to eq("got" => { "tags" => %w[a], "name" => "y" })
        expect(details(request(app, :get, "/q?name=x"))).to eq([{ "loc" => %w[query tags], "msg" => "Field required", "type" => "missing" }])
      end

      it "does the same for form and header models" do
        expect(body_of(request(app, :post, "/f", env: form("tags=b&tags=a&name=x")))).to eq("got" => { "tags" => %w[b a], "name" => "x" })
        expect(body_of(request(app, :post, "/f", env: form("tags=a&name=x")))).to eq("got" => { "tags" => %w[a], "name" => "x" })
        expect(details(request(app, :post, "/f", env: form("name=x"))).map { |d| d["loc"] }).to eq([%w[body tags]])
        expect(body_of(request(app, :get, "/h", env: { "HTTP_TAGS" => "b, a", "HTTP_NAME" => "x" })))
          .to eq("got" => { "tags" => %w[b a], "name" => "x" })
      end
    end

    describe "coercion rules" do
      let(:app) do
        out = echo
        app_for do
          Get "/x"
          Output out
          Params i: Query[Integer, default: 0], f: Query[Float, default: 0.0], b: Query[Boolean, default: false]
          define_method(:x) { |i:, f:, b:| { got: [i, f, b] } }
        end
      end

      def type_of(query) = details(request(app, :get, "/x?#{query}"))&.first&.fetch("type")

      it "parses integers with an explicit grammar" do
        expect(body_of(request(app, :get, "/x?i=-7"))["got"][0]).to eq(-7)
        expect(body_of(request(app, :get, "/x?i=%2B3"))["got"][0]).to eq(3)
        expect(body_of(request(app, :get, "/x?i=007"))["got"][0]).to eq(7)
        ["%201", "1_000", "0x1A", "1.0", "", "1e3"].each { |text| expect(type_of("i=#{text}")).to eq("int_parsing"), text }
      end

      it "parses floats with an explicit grammar and rejects non-finite values" do
        { "1.5" => 1.5, ".5" => 0.5, "5." => 5.0, "1e3" => 1000.0, "-2E-1" => -0.2, "3" => 3.0 }.each do |text, value|
          expect(body_of(request(app, :get, "/x?f=#{text}"))["got"][1]).to eq(value), text
        end
        %w[NaN inf Infinity 1_0 0x1 %201.5 .].each { |text| expect(type_of("f=#{text}")).to eq("float_parsing"), text }
        expect(type_of("f=1e999")).to eq("finite_number") # parses, but not to a finite number
      end

      it "reads booleans case-insensitively in lax mode: true/1/on/yes/t/y and false/0/off/no/f/n" do
        %w[true TRUE 1 on Yes t Y].each { |text| expect(body_of(request(app, :get, "/x?b=#{text}"))["got"][2]).to be(true), text }
        %w[false 0 OFF no f N].each { |text| expect(body_of(request(app, :get, "/x?b=#{text}"))["got"][2]).to be(false), text }
        %w[2 truthy yess].each { |text| expect(type_of("b=#{text}")).to eq("bool_parsing"), text }
      end

      it "never stringifies JSON values" do
        out = echo
        json_app = app_for do
          Post "/x"
          Output out
          Params name: Body[String], count: Body[Integer], ratio: Body[Float]
          define_method(:x) { |name:, count:, ratio:| { got: [name, count, ratio] } }
        end
        expect(body_of(request(json_app, :post, "/x", json: { name: "a", count: 2.0, ratio: 1 }))).to eq("got" => ["a", 2, 1.0])
        expect(details(request(json_app, :post, "/x", json: { name: 5, count: 1, ratio: 1 })).map { |d| d["type"] }).to eq(["string_type"])
      end
    end

    describe "Header" do
      it "translates underscores to hyphens by default, uses alias: for any other name, and splits lists" do
        out = echo
        app = app_for do
          Get "/x"
          Output out
          Params user_agent: Header[String], trace: Header[Optional[String], alias: "X-Trace-Id", default: nil],
                 legacy_key: Header[Optional[String], alias: "legacy_key", default: nil], tags: Header[List[String], default: []]
          define_method(:x) { |user_agent:, trace:, legacy_key:, tags:| { got: [user_agent, trace, legacy_key, tags] } }
        end
        env = { "HTTP_USER_AGENT" => "curl", "HTTP_X_TRACE_ID" => "t", "HTTP_LEGACY_KEY" => "l", "HTTP_TAGS" => "a, b" }
        expect(body_of(request(app, :get, "/x", env: env))).to eq("got" => ["curl", "t", "l", %w[a b]])
        expect(details(request(app, :get, "/x"))).to eq([{ "loc" => %w[header user-agent], "msg" => "Field required", "type" => "missing" }])
      end

      it "reads a model's fields as individual headers" do
        out = echo
        app = app_for do
          Get "/x"
          Output out
          Params trace: Header[TraceIn]
          define_method(:x) { |trace:| { got: trace } }
        end
        expect(body_of(request(app, :get, "/x", env: { "HTTP_X_REQUEST_ID" => "r", "HTTP_X_SPAN" => "2" })))
          .to eq("got" => { "x_request_id" => "r", "x_span" => 2 })
        expect(details(request(app, :get, "/x", env: { "HTTP_X_SPAN" => "s" })).map { |d| d.values_at("type", "loc") })
          .to eq([["missing", %w[header x-request-id]], ["int_parsing", %w[header x-span]]])
      end
    end

    it "reads cookies by name or alias:, and cookie models field by field" do
      out = echo
      app = app_for do
        Get "/x"
        Output out
        Params session: Cookie[String, alias: "session_id"], prefs: Cookie[PrefsIn]
        define_method(:x) { |session:, prefs:| { got: [session, prefs] } }
      end
      expect(body_of(request(app, :get, "/x", env: { "HTTP_COOKIE" => "session_id=s; theme=dark" }))).to eq("got" => ["s", { "theme" => "dark" }])
      expect(details(request(app, :get, "/x")).map { |d| d["loc"] }).to eq([%w[cookie session_id], %w[cookie theme]])
    end

    describe "Body" do
      it "gives a single Body parameter the whole document" do
        out = echo
        app = app_for do
          Post "/model"
          Output out
          Params item: Body[ItemIn]
          define_method(:model) { |item:| { got: item.name } }

          Post "/scalar"
          Output out
          Params count: Body[Integer]
          define_method(:scalar) { |count:| { got: count } }
        end
        expect(body_of(request(app, :post, "/model", json: { name: "Lamp", price: 1 }))).to eq("got" => "Lamp")
        expect(body_of(request(app, :post, "/scalar", json: "5"))).to eq("got" => 5)
        expect(details(request(app, :post, "/model"))).to eq([{ "loc" => ["body"], "msg" => "Field required", "type" => "missing" }])
      end

      it "embeds with embed: true under the alias, and several Body parameters automatically, defaults per field" do
        out = echo
        app = app_for do
          Post "/one"
          Output out
          Params item: Body[ItemIn, embed: true, alias: "payload"]
          define_method(:one) { |item:| { got: item.name } }

          Patch "/items/{id}"
          Output out
          Params id: Path[Integer], item: Body[ItemIn], importance: Body[Integer, default: 0]
          define_method(:update) { |id:, item:, importance:| { got: [id, item.name, importance] } }
        end
        expect(body_of(request(app, :post, "/one", json: { payload: { name: "Book", price: 20 } }))).to eq("got" => "Book")
        expect(details(request(app, :post, "/one", json: { name: "Book", price: 20 })).map { |d| d["loc"] }).to eq([%w[body payload]])
        expect(body_of(request(app, :patch, "/items/2", json: { item: { name: "B", price: 1 }, importance: 3 }))).to eq("got" => [2, "B", 3])
        expect(body_of(request(app, :patch, "/items/2", json: { item: { name: "B", price: 1 } }))).to eq("got" => [2, "B", 0])
        expect(details(request(app, :patch, "/items/2", json: "[1]")).first["type"]).to eq("model_attributes_type")
      end

      it "refuses a JSON number of more than 10 000 digits before it is read, and takes the digits as text" do
        out = echo
        app = app_for do
          Post "/any"
          Output out
          Params value: Body[Any, embed: true], note: Body[String, embed: true, default: ""]
          define_method(:any) { |value:, note:| { got: [value.to_s.size, note.size] } }
        end
        digits = "7" * 10_000
        post = lambda do |json|
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          response = request(app, :post, "/any", json: json)
          [response, Process.clock_gettime(Process::CLOCK_MONOTONIC) - started]
        end
        expect(body_of(post.call(%({"value":#{digits}})).first)).to eq("got" => [10_000, 0])
        expect(body_of(post.call(%({"value":"#{digits}7","note":"a \\" #{digits}7"})).first)).to eq("got" => [10_001, 10_005])
        [%({"value":#{digits}7}), %({"note":"a\\"","value":[1,-#{digits}7]}), %({"value":0.#{digits}7}), %({"value":#{'7' * 1_000_000}})].each do |json|
          response, seconds = post.call(json)
          expect(details(response)).to eq([{ "type" => "json_invalid", "loc" => ["body"], "msg" => "JSON decode error",
                                             "ctx" => { "error" => "a number of more than 10000 digits" } }])
          expect(seconds).to be < 0.15 # it takes 0.01 s; reading a million digits 0.2 s
        end
        # json 2 reads comments; a quote in one starts no String.
        expect(details(post.call(%({"value":/*"*/#{digits}7/*"*/})).first).first["ctx"]).to eq("error" => "a number of more than 10000 digits")
      end

      it "takes no longer for numbers of just as many digits as they may have, and for text that never ends" do
        within = (["7" * 10_000] * 20).join(",")
        text = %("#{'7' * 10_001}")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        expect([within, "[#{text},#{within}]", %([#{text},"#{'\\"' * 100_000}), "[#{text},#{'/*' * 100_000}"].map { |json| R::Runtime::Scan.long_number?(json) }).to all(be(false))
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.5 # looking again from every digit takes 3 s
        expect(["7" * 10_001, "[1,#{text},#{within},-#{'7' * 10_001}]"].map { |json| R::Runtime::Scan.long_number?(json) }).to all(be(true))
      end

      it "answers malformed JSON and wrong media types" do
        out = echo
        app = app_for do
          Post "/items"
          Output out
          Params item: Body[ItemIn]
          define_method(:create) { |item:| { got: 1 } }
        end
        expect(details(request(app, :post, "/items", json: "{x")).first).to include("type" => "json_invalid", "loc" => ["body"])
        expect(details(request(app, :post, "/items", env: { input: "{}", "CONTENT_TYPE" => "text/plain" })).first)
          .to include("type" => "media_type", "msg" => 'Expected application/json, got "text/plain"')
      end

      # JSON has only text for them, so the model's own `validate_json` reads it in both modes.
      describe "of a mode: :strict model" do
        let(:event) { stub_const("EventIn", strict(day: Date, at_time: Time, seats: Adornment::Model::Map[Integer, String])) }
        let(:sent) { { day: "2026-10-25", at_time: "2026-10-25T10:00:00Z", seats: { "7" => "Ada" } } }
        let(:read) { { day: Date.new(2026, 10, 25), at_time: Time.utc(2026, 10, 25, 10), seats: { 7 => "Ada" } } }

        # What the action gets for a body, or the errors.
        def got(marker, json, **options)
          out = echo
          seen = nil
          app = app_for(**options) do
            Post "/a"
            Output out
            Params data: marker
            define_method(:a) do |data:|
              seen = data
              { got: 1 }
            end
          end
          response = request(app, :post, "/a", json: json)
          response.status == 200 ? seen : details(response).map { |d| [d["loc"], d["type"]] }
        end

        it "reads the text of a Date, a Time and a map's key, wherever the model is" do
          expect(got(Body[event], sent).to_h).to eq(read)
          expect(got(Body[event, embed: true], { data: sent }).to_h).to eq(read)
          expect(got(Body[event], sent.except(:at_time).merge(atTime: sent[:at_time]), casing: :camel).to_h).to eq(read)
          expect(got(Body[Models.build(event: event)], { event: sent }).event.to_h).to eq(read)
          expect(got(Body[event], sent.merge(day: "2026-02-30"))).to eq([[%w[body day], "date_parsing"]])
        end

        it "reads it in a list of them too" do
          expect(got(Body[R::List[event]], [sent, sent]).map(&:to_h)).to eq([read, read])
          expect(got(Body[R::List[event]], [sent.merge(day: "soon")])).to eq([[["body", 0, "day"], "date_parsing"]])
        end

        it "converts no other text" do
          other = strict(count: Integer, price: Float, on: R::Boolean)
          expect(got(Body[other], { count: "1", price: "1.5", on: "true" }))
            .to eq([%w[count int_type], %w[price float_type], %w[on bool_type]].map { |field, type| [["body", field], type] })
        end

        it "is read by its own validate when it has one" do
          event.define_singleton_method(:validate) { |input| super(input.merge("day" => Date.new(2020), "at_time" => Time.at(0), "seats" => {})) }
          expect(got(Body[event], sent).day).to eq(Date.new(2020))
        end
      end
    end

    describe "Body metadata beside a model reference" do
      let(:app) do
        out = echo
        app_for do
          Post "/items"
          Output out
          Params item: Body[ItemIn, default: ItemIn.new(name: "Book", price: 1.5, tags: nil), description: "An item",
                                    examples: [{ name: "Lamp", price: 2.0 }], json_schema_extra: { "x-kind" => "item" }]
          define_method(:create) { |item:| { got: item } }

          Put "/items"
          Output out
          Params item: Body[ItemIn, description: "Replacement"]
          define_method(:replace) { |item:| { got: item } }

          Patch "/items"
          Output out
          Params item: Body[Optional[ItemIn], default: nil, description: "Maybe"]
          define_method(:change) { |item:| { got: item } }
        end
      end

      let(:doc) { JSON.parse(JSON.generate(app.openapi)) }

      def body_doc(method) = doc.dig("paths", "/items", method, "requestBody")

      it "keeps the default, description, examples and extra keywords next to the $ref; a default makes the body optional" do
        expect(body_doc("post")).to eq(
          "description" => "An item", "required" => false,
          "content" => { "application/json" => { "schema" => {
            "$ref" => "#/components/schemas/ItemIn", "description" => "An item", "examples" => [{ "name" => "Lamp", "price" => 2.0 }],
            "x-kind" => "item", "default" => { "name" => "Book", "price" => 1.5, "tags" => nil }
          } } }
        )
        expect(body_of(request(app, :post, "/items"))).to eq("got" => { "name" => "Book", "price" => 1.5, "tags" => nil })
      end

      it "gives each parameter its own metadata and leaves the shared component alone" do
        schema = { "$ref" => "#/components/schemas/ItemIn", "description" => "Replacement" }
        expect(body_doc("put")).to eq("description" => "Replacement", "required" => true, "content" => { "application/json" => { "schema" => schema } })
        component = doc.dig("components", "schemas", "ItemIn")
        expect(component.keys).not_to include("description", "default", "examples", "x-kind")
        expect(component["title"]).to eq("ItemIn")
      end

      it "keeps the null union of a nilable model with its metadata" do
        expect(body_doc("patch")["required"]).to be(false)
        expect(body_doc("patch").dig("content", "application/json", "schema"))
          .to include("anyOf" => [{ "$ref" => "#/components/schemas/ItemIn" }, { "type" => "null" }], "description" => "Maybe", "default" => nil)
      end

      it "is a valid OpenAPI 3.1 document" do
        require "json_schemer"
        expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
      end
    end

    describe "Form and Upload" do
      it "reads URL-encoded and multipart fields, keeping repeated values, and form models" do
        out = echo
        app = app_for do
          Post "/login"
          Output out
          Params username: Form[String], password: Form[String], remember: Form[Boolean, default: false],
                 roles: Form[List[String], default: []]
          define_method(:login) { |username:, password:, remember:, roles:| { got: [username, password, remember, roles] } }

          Post "/model"
          Output out
          Params data: Form[FormIn]
          define_method(:model) { |data:| { got: data } }
        end
        expect(body_of(request(app, :post, "/login", env: form("username=a&username=ann&password=x&roles=r2&roles=r1"))))
          .to eq("got" => ["ann", "x", false, %w[r2 r1]])
        expect(body_of(request(app, :post, "/login", env: multipart([%w[username bob], %w[password y], %w[remember on], %w[roles a], %w[roles b]]))))
          .to eq("got" => ["bob", "y", true, %w[a b]])
        expect(body_of(request(app, :post, "/model", env: form("n=4")))).to eq("got" => { "n" => 4, "label" => nil })
        expect(details(request(app, :post, "/model", env: form("n=4&other=1"))).map { |d| d["type"] }).to eq(["extra_forbidden"])
        expect(details(request(app, :post, "/model", env: form("n=x"))).map { |d| d.values_at("type", "loc") }).to eq([["int_parsing", %w[body n]]])
        expect(details(request(app, :post, "/login", json: { username: "a" })).first).to include("type" => "media_type", "loc" => ["body"])
      end

      it "passes uploads, repeated unbracketed part names as an Array in wire order, and applies upload defaults" do
        out = echo
        app = app_for do
          Post "/attachments"
          Output out
          Params file: Upload, thumbnail: Upload[UploadFile, default: nil],
                 attachments: Upload[List[UploadFile], alias: "documents", default: []], caption: Form[String, default: ""]
          define_method(:attach) do |file:, thumbnail:, attachments:, caption:|
            { got: [file.filename, file.read, thumbnail, attachments.map(&:filename), caption] }
          end
        end
        parts = [["file", ["a.txt", "hello"]], ["documents", ["2.pdf", "b"]], %w[caption c], ["documents", ["1.pdf", "a"]], ["documents", ["3.pdf", "c"]]]
        expect(body_of(request(app, :post, "/attachments", env: multipart(parts))))
          .to eq("got" => ["a.txt", "hello", nil, %w[2.pdf 1.pdf 3.pdf], "c"])
        expect(body_of(request(app, :post, "/attachments", env: multipart([["file", ["a.txt", "x"]], ["documents[]", ["b.pdf", "b"]]]))))
          .to eq("got" => ["a.txt", "x", nil, ["b.pdf"], ""]) # bracketed names are still read for lists
        expect(details(request(app, :post, "/attachments", env: form("file=x")))).to eq([
                                                                                          { "loc" => %w[body file], "msg" => "Value error, Expected UploadFile, received: String", "type" => "value_error" }
                                                                                        ])
        expect(details(request(app, :post, "/attachments", env: multipart([%w[caption n]]))))
          .to eq([{ "loc" => %w[body file], "msg" => "Field required", "type" => "missing" }])
      end

      it "keeps Rack's multipart limits and answers them like other malformed bodies, cleaning up the files" do
        created = []
        allow(Rack::Multipart::Parser::TEMPFILE_FACTORY).to receive(:call).and_wrap_original do |original, *args|
          original.call(*args).tap { |file| created << file }
        end
        out = echo
        app = app_for do
          Post "/many"
          Output out
          Params files: Upload[List[UploadFile]]
          define_method(:many) { |files:| { got: files.size } }
        end
        parts = Array.new(3) { |i| ["files", ["#{i}.txt", "x"]] }
        expect(body_of(request(app, :post, "/many", env: multipart(parts)))).to eq("got" => 3)
        previous = Rack::Utils.multipart_file_limit
        Rack::Utils.multipart_file_limit = 2
        response = request(app, :post, "/many", env: multipart(parts))
        expect(response.status).to eq(422)
        expect(details(response).first).to include("type" => "form_invalid", "loc" => ["body"])
        expect(created.map(&:closed?).uniq).to eq([true])
      ensure
        Rack::Utils.multipart_file_limit = previous if previous
      end

      it "reads an UploadFile sequentially, in chunks, with seek and rewind" do
        out = echo
        app = app_for do
          Post "/chunks"
          Output out
          Params file: Upload
          define_method(:chunks) do |file:|
            chunks = []
            while (chunk = file.read(4)) && chunks.size < 10
              chunks << chunk
            end
            rest = file.read
            file.seek(6)
            middle = file.read(5)
            file.rewind
            { got: [chunks, rest, middle, file.read] }
          end
        end
        response = request(app, :post, "/chunks", env: multipart([["file", ["a.txt", "hello world!"]]]))
        expect(body_of(response)).to eq("got" => [["hell", "o wo", "rld!"], "", "world", "hello world!"])
      end

      it "refuses text where a file is expected" do
        app = app_for do
          Post "/files"
          Output nil, status: 204
          Params one: Upload, many: Upload[List[UploadFile]]
          define_method(:files) { |one:, many:| nil }
        end
        response = request(app, :post, "/files", env: multipart([%w[one text], ["many", ["a.txt", "a"]], %w[many text]]))
        message = "Value error, Expected UploadFile, received: String"
        expect(details(response).map { |error| error.values_at("loc", "msg") }).to eq([[%w[body one], message], [["body", "many", 1], message]])
      end

      it "describes an UploadFile by its name, type and size" do
        out = echo
        app = app_for do
          Post "/file"
          Output out
          Params file: Upload
          define_method(:file) { |file:| { got: [file.inspect, file.size] } }
        end
        response = request(app, :post, "/file", env: multipart([["file", ["a.txt", "hello"]]]))
        expect(body_of(response)).to eq("got" => ['#<Adornment::API::UploadFile "a.txt" text/plain 5 bytes>', 5])
      end

      it "reads a multipart body sent without a content-length" do
        app = app_for do
          Post "/file"
          Output nil, status: 204
          Params file: Upload
          define_method(:file) { |file:| nil }
        end
        env = Rack::MockRequest.env_for("/file", method: "POST", **multipart([["file", ["a.txt", "hello"]]])).except("CONTENT_LENGTH")
        expect(app.call(env).first).to eq(204)
      end

      it "answers as before when a tempfile cannot be removed" do
        app = app_for do
          Post "/file"
          Output nil, status: 204
          Params file: Upload
          define_method(:file) do |file:|
            file.io.define_singleton_method(:close!) { super(); raise Errno::EACCES }
            nil
          end
        end
        expect(request(app, :post, "/file", env: multipart([["file", ["a.txt", "hello"]]])).status).to eq(204)
      end

      it "closes and unlinks multipart tempfiles after the response, after a downstream failure and after a parser failure" do
        kept = []
        app = app_for do
          Post "/ok"
          Output nil, status: 204
          Params file: Upload
          define_method(:ok) do |file:|
            kept << file.io
            nil
          end

          Post "/boom"
          Output nil, status: 204
          Params file: Upload
          define_method(:boom) do |file:|
            kept << file.io
            raise "downstream"
          end

          Post "/later"
          Output nil, status: 204
          Params file: Upload
          define_method(:later) do |file:|
            kept << file.io
            raise NotImplementedError
          end
        end
        request(app, :post, "/ok", env: multipart([["file", ["a.txt", "a"]]]))
        request(app, :post, "/boom", env: multipart([["file", ["b.txt", "b"]]]))
        expect(request(app, :post, "/later", env: multipart([["file", ["c.txt", "c"]]]).merge("rack.errors" => StringIO.new)).status).to eq(500)
        expect(kept.size).to eq(3)
        expect(kept.map(&:closed?)).to eq([true, true, true])
        expect(kept.map { |f| f.path.nil? || !File.exist?(f.path) }).to eq([true, true, true])
        kept.clear

        strict = build(endpoint("StrictUpload") do
          Post "/boom"
          Output nil, status: 204
          Params file: Upload
          define_method(:boom) do |file:|
            kept << file.io
            raise "strict"
          end
        end, strict: true)
        expect { request(strict, :post, "/boom", env: multipart([["file", ["c.txt", "c"]]])) }.to raise_error(RuntimeError, "strict")
        expect(kept.last).to be_closed

        created = []
        allow(Rack::Multipart::Parser::TEMPFILE_FACTORY).to receive(:call).and_wrap_original do |original, *args|
          original.call(*args).tap { |file| created << file }
        end
        env = multipart([["file", ["d.txt", "d" * 50]]])
        env[:input] = env[:input].sub(/--AdornmentBoundary--\r\n\z/, "") # truncated: the parser fails after the file part began
        response = request(app, :post, "/ok", env: env)
        expect(response.status).to eq(422)
        expect(details(response).first).to include("type" => "form_invalid", "loc" => ["body"])
        expect(created).not_to be_empty
        expect(created.map(&:closed?).uniq).to eq([true])
      end
    end

    describe "documented defaults" do
      it "leaves out cyclic defaults, documents shared acyclic and nested ones by value, and keeps runtime defaults" do
        self_array = []
        self_array << self_array
        self_hash = {}
        self_hash[:me] = self_hash
        indirect = []
        indirect << { "back" => indirect }
        shared = { "k" => ["v"] }
        repeated = [shared, shared, [shared]]
        nested = [["a", { "b" => [1, 2.5, nil, true, :c] }]]
        out = echo
        app = app_for do
          Get "/d"
          Output out
          Params a: Query[List[Any], default: self_array], h: Query[Any, default: self_hash], i: Query[List[Any], default: indirect],
                 r: Query[List[Any], default: repeated], n: Query[List[Any], default: nested]
          define_method(:d) do |a:, h:, i:, r:, n:|
            { got: [a[0].equal?(a), h[:me].equal?(h), i[0]["back"].equal?(i), r[0].equal?(r[1]), n] }
          end
        end

        schemas = JSON.parse(JSON.generate(app.openapi)).dig("paths", "/d", "get", "parameters").to_h { |p| [p["name"], p["schema"]] }
        expect(schemas.values_at("a", "h", "i").map { |schema| schema.key?("default") }).to eq([false, false, false])
        expect(schemas["r"]["default"]).to eq([{ "k" => ["v"] }, { "k" => ["v"] }, [{ "k" => ["v"] }]])
        expect(schemas["n"]["default"]).to eq([["a", { "b" => [1, 2.5, nil, true, "c"] }]])
        expect(body_of(request(app, :get, "/d"))).to eq("got" => [true, true, true, true, [["a", { "b" => [1, 2.5, nil, true, "c"] }]]])
      end
    end

    describe "Request and Response" do
      it "passes the request, and a response whose status, headers and cookies are merged into the result" do
        out = echo
        app = app_for do
          Post "/x"
          Output out, status: 201
          Output out, status: 202
          Params request: Request, response: Response
          define_method(:x) do |request:, response:|
            response.status = 202
            response.headers["x-seen"] = request.path
            response.set_cookie("theme", "dark")
            { got: request.env["REQUEST_METHOD"] }
          end
        end
        response = request(app, :post, "/x")
        expect([response.status, response.headers["x-seen"], response_cookies(response), body_of(response)])
          .to eq([202, "/x", ["theme=dark"], { "got" => "POST" }])
      end
    end

    it "agrees with its OpenAPI document: a documented parameter is missing at runtime exactly when it is required" do
      out = echo
      klass = endpoint("AgreementEndpoint") do
        Get "/a/{id}"
        Output out
        Params id: Path[Integer], need: Query[Integer], opt: Query[Integer, default: 2], none: Query[Optional[String], default: nil],
               head: Header[String], soft: Header[String, default: "s"], cook: Cookie[String], keep: Cookie[String, default: "k"]
        def a(id: 1, need: 1, opt: 1, none: "x", head: "h", soft: "x", cook: "c", keep: "x") = { got: 1 }
      end
      app = build(klass)
      documented = app.openapi.dig("paths", "/a/{id}", "get", "parameters").to_h { |p| [[p["in"], p["name"]], p["required"]] }
      missing = details(request(app, :get, "/a/1")).map { |d| d["loc"] }
      expect(documented.select { |_, required| required }.keys - [%w[path id]]).to match_array(missing)
      expect(documented).to eq(%w[path id] => true, %w[query need] => true, %w[query opt] => false, %w[query none] => false,
                               %w[header head] => true, %w[header soft] => false, %w[cookie cook] => true, %w[cookie keep] => false)
    end

    describe "validation ownership" do
      let(:endpoint_class) do
        out = echo
        endpoint("SearchEndpoint") do
          Get "/search"
          Output out
          Params term: Query[String, alias: "q", title: "Search term", description: "Text used to match item names",
                                     examples: ["ruby"], min_length: 2, max_length: 80],
                 tags: Query[List[String], max_items: 2, default: []],
                 code: Query[String, pattern: /\A[a-z]+\z/, default: "abc"],
                 page: Query[Integer, ge: 1, default: 1]
          define_method(:search) { |term:, tags:, code:, page:| { got: [term, tags, code, page] } }
        end
      end

      it "documents the constraints from the parameter's Field" do
        app = build(endpoint_class)
        schemas = app.openapi.dig("paths", "/search", "get", "parameters").to_h { |p| [p["name"], p["schema"]] }
        expect(schemas["q"]).to include("minLength" => 2, "maxLength" => 80, "title" => "Search term", "examples" => ["ruby"])
        expect(schemas["tags"]).to include("maxItems" => 2) # the collection's size, not its elements
        expect(schemas["code"]).to include("pattern" => "^[a-z]+$", "default" => "abc") # the Regexp as ECMA-262
        expect(schemas["page"]).to include("minimum" => 1, "default" => 1)
      end

      it "enforces them always, with adornment-model's checks and messages" do
        app = build(endpoint_class)
        expect(details(request(app, :get, "/search?q=r"))).to eq([
                                                                   { "loc" => %w[query q], "msg" => "String should have at least 2 characters", "type" => "string_too_short", "ctx" => { "min_length" => 2 } }
                                                                 ])
        expect(details(request(app, :get, "/search?q=ru&tags=a&tags=b&tags=c")).first["type"]).to eq("too_long")
        expect(details(request(app, :get, "/search?q=ru&page=0")).first["type"]).to eq("greater_than_equal")
        expect(body_of(request(app, :get, "/search?q=ru&code=abc"))["got"][2]).to eq("abc")
        # \A and \z are absolute anchors: a value with a matching line is still a mismatch
        expect(details(request(app, :get, "/search?q=ru&code=#{CGI.escape("ABC\nabc")}")).first["type"]).to eq("string_pattern_mismatch")
        expect(details(request(app, :get, "/search?q=ru&code=#{CGI.escape("abc\n")}")).first["type"]).to eq("string_pattern_mismatch")
        expect(details(request(app, :get, "/search?q=ru&code=X"))).to eq([
                                                                           { "loc" => %w[query code], "msg" => "String should match pattern '\\A[a-z]+\\z'", "type" => "string_pattern_mismatch",
                                                                             "ctx" => { "pattern" => "\\A[a-z]+\\z" } }
                                                                         ])
      end

      it "runs custom plugins after coercion, never on defaults" do
        compiled = []
        plugin = Module.new do
          define_singleton_method(:compile) do |parameter|
            compiled << [parameter.name, parameter.kind, parameter.wire, parameter.type]
            next nil unless parameter.type == Integer

            -> (value) { value.odd? ? [R::Schema::Issue.new(type: "odd", path: [], message: "must be even", input: value)] : nil }
          end
        end
        out = echo
        app = build(endpoint do
          Get "/n"
          Output out
          Params n: Query[Integer, default: 1], s: Query[String, default: "x"]
          define_method(:n) { |n:, s:| { got: n } }
        end, validators: [plugin])
        expect(compiled).to eq([[:n, :query, "n", Integer], [:s, :query, "s", String]])
        expect(body_of(request(app, :get, "/n"))).to eq("got" => 1) # the default is not validated
        expect(details(request(app, :get, "/n?n=3"))).to eq([{ "loc" => %w[query n], "msg" => "must be even", "type" => "odd" }])
      end

      it "reports a parameter that a plugin does not support when the app is built" do
        plugin = Module.new
        plugin.define_singleton_method(:compile) { |parameter| raise R::Validation::Unsupported, "#{parameter.name}: no Floats, please" }
        problems = registry_problems do
          build(endpoint do
            Get "/n"
            Output nil, status: 204
            Params n: Query[Float]
            define_method(:n) { |n:| nil }
          end, validators: [plugin])
        end
        expect(problems).to eq(["n: no Floats, please"])
      end

      it "rejects a constraint value of the wrong kind where it is written" do
        expect { Query[String, pattern: "^[a-z]+$"] }.to raise_error(Adornment::Model::DefinitionError, /pattern: must be a Regexp/)
        expect { Query[List[String], max_length: 2] }
          .to raise_error(Adornment::Model::DefinitionError, /max_length: applies to the items, not the list; did you mean List\[String, max_length: 2\]/)
      end
    end

    describe "errors" do
      it "keeps errors structured; the renderer is replaceable, also for errors raised by actions" do
        renderer = Class.new(R::Runtime::Renderers::Default) do # documents errors as the default renderer does
          def render(error, headers, _context)
            text = error.is_a?(R::RequestValidationError) ? error.details.map { |e| "#{e.loc.join('.')}:#{e.type}" }.join(",") : error.code
            [error.status, headers.merge("content-type" => "text/plain"), [text]]
          end
        end.new
        app = app_for(error_renderer: renderer) do
          Get "/x"
          Output nil
          Params page: Query[Integer]
          define_method(:x) do |page:|
            raise R::RequestValidationError.new(details: [R::ErrorDetail.new(type: "too_big", loc: %w[query page], msg: "too big")]) if page > 9

            nil
          end
        end
        expect([request(app, :get, "/x?page=a").status, request(app, :get, "/x?page=a").body]).to eq([422, "query.page:int_parsing"])
        expect(request(app, :get, "/x?page=10").body).to eq("query.page:too_big")
        default = app_for do
          Get "/x"
          Output nil
          define_method(:x) { raise R::RequestValidationError.new(details: [R::ErrorDetail.new(type: "too_big", loc: %w[query page], msg: "too big")]) }
        end
        expect(body_of(request(default, :get, "/x"))).to eq("detail" => [{ "loc" => %w[query page], "msg" => "too big", "type" => "too_big" }])
      end

      it "collects every failure across sources in one response" do
        out = echo
        app = app_for do
          Post "/items/{id}"
          Output out
          Params id: Path[Integer], limit: Query[Integer], trace: Header[Integer], sid: Cookie[String], item: Body[ItemIn]
          define_method(:x) { |id:, limit:, trace:, sid:, item:| { got: 1 } }
        end
        response = request(app, :post, "/items/x?limit=y", env: { "HTTP_TRACE" => "z" }, json: { price: 1 })
        expect(details(response).map { |d| [d["loc"], d["type"]] }).to contain_exactly(
          [%w[path id], "int_parsing"], [%w[query limit], "int_parsing"], [%w[header trace], "int_parsing"],
          [%w[cookie sid], "missing"], [%w[body name], "missing"]
        )
      end
    end

    describe "markers" do
      it "accepts bare markers that need no arguments, normalized with build" do
        params = R::Params.new(request: Request, response: Response, scopes: SecurityScopes, file: Upload)
        expect(params[:request]).to eq(Request[])
        expect(params[:file]).to eq(Upload[UploadFile])
        expect(params.parameters.values).to all(be_frozen)
      end

      it "rejects bare markers that need arguments" do
        %i[Path Query Header Cookie Body Form Dep Security].each do |name|
          marker = Adornment::API::Parameters.const_get(name)
          expect { R::Params.new(x: marker) }.to raise_error(ArgumentError, /bare #{name} needs arguments/), name.to_s
        end
      end

      it "rejects unsupported options and option values where they are written" do
        expect { Header[String, convert_underscores: false] }.to raise_error(Adornment::Model::DefinitionError, /unknown keyword convert_underscores:/)
        expect { Query[FiltersIn, extra: :forbid] }.to raise_error(Adornment::Model::DefinitionError, /unknown keyword extra:/)
        expect { Path[Integer, default: 1] }.to raise_error(ArgumentError, /Path\[\.\.\.\] does not take default: \(path parameters are always required/)
        expect { Path[Integer, alias: "x"] }.to raise_error(ArgumentError, /does not take alias:/)
        %i[Request Response SecurityScopes].each do |name|
          expect { Adornment::API::Parameters.const_get(name)[default: 1] }.to raise_error(ArgumentError, /does not take default:/)
        end
        expect { Dep[String, default: nil] }.to raise_error(ArgumentError, /does not take default:/)
        expect { Security[String, default: nil] }.to raise_error(ArgumentError, /does not take default:/)
        expect { Upload[UploadFile, default: []] }.to raise_error(ArgumentError, /default: must be nil/)
        expect { Upload[List[UploadFile], default: [1]] }.to raise_error(ArgumentError, /default: must be nil or \[\]/)
        expect { Upload[List[UploadFile], default: nil] }.not_to raise_error
        expect { Upload[String] }.to raise_error(ArgumentError, /Upload takes UploadFile/)
        # the type, the default and the constraints are the Field's (adornment-model's checks and messages)
        expect { Query[String, ge: 1] }.to raise_error(Adornment::Model::DefinitionError, /ge: is not a constraint of String/)
        expect { Query[Integer, pattern: /x/] }.to raise_error(Adornment::Model::DefinitionError, /pattern: is not a constraint of Integer/)
        expect { Query[String, pattern: "x"] }.to raise_error(Adornment::Model::DefinitionError, /pattern: must be a Regexp/)
        expect { Query[String, max_length: -1] }.to raise_error(Adornment::Model::DefinitionError, /non-negative Integer/)
        expect { Query[Integer, default: "1"] }.to raise_error(Adornment::Model::DefinitionError, /default: must be/)
        expect { Body[ItemIn, embed: "yes"] }.to raise_error(ArgumentError, /embed: must be true or false/)
        expect { Query[String, alias: ""] }.to raise_error(ArgumentError, /alias: must be a non-empty String/)
        expect { Dep[:repo] }.to raise_error(ArgumentError, /symbol keys are not supported/)
        expect { Security[String, scopes: "x"] }.to raise_error(ArgumentError, /scopes: must be an Array of Strings/)
        expect { Path[Optional[Integer]] }.to raise_error(ArgumentError, /Path takes a scalar type/)
      end

      it "rejects documentation of the wrong kind where it is written, all of it at once" do
        expect { Query[Integer, title: :page, description: 1, examples: 2, deprecated: "no"] }
          .to raise_error(ArgumentError, "Query[...] deprecated: must be true or false, got \"no\"; title: must be a String, got :page; " \
                                         "description: must be a String, got 1; examples: must be an Array, got 2")
      end

      it "defines the model types under Adornment::API, visible through Parameters, never at the top level" do
        expect([Boolean, Optional, List, Any, UploadFile]).to eq([R::Boolean, R::Optional, R::List, R::Any, R::UploadFile])
        expect([R::Boolean, R::Optional, R::List, R::Any]).to eq([Adornment::Model::Boolean, Adornment::Model::Optional, Adornment::Model::List, Adornment::Model::Any])
        expect(%i[Boolean Optional List Query Path Params UploadFile].select { |c| Object.const_defined?(c, false) }).to eq([])
        expect(Optional[String]).to be_frozen.and eq(Optional[String])
        # a parameter's type is its Field's, checked where it is written
        expect { R::Parameters::Query[R::Optional[R::Optional[String]], default: nil] }
          .to raise_error(Adornment::Model::DefinitionError, /Optional\[Optional\[\.\.\.\]\] is redundant/)
        expect { R::Parameters::Query[[Integer]] }.to raise_error(Adornment::Model::DefinitionError, /\[Integer\] is not a type: write a list as List\[Integer\]/)
      end
    end

    describe "declaration checks at attachment" do
      it "builds Params as an ordinary adornment-core method annotation; core has no Params API of its own" do
        expect(R::Params.ancestors).to include(Adornment::Annotation)
        expect(R::Params.repeatable?).to be(false)
        expect(defined?(Adornment::Params)).to be_nil
        expect(Adornment).not_to respond_to(:read_parameters)
        expect(R::Params.new(id: Path[Integer]).inspect).to eq("Params(id: Path[Integer])")
        expect { R::Params.new(Path[Integer]) }.to raise_error(ArgumentError, /wrong number of arguments \(given 1, expected 0\)/)
        expect { R::Params.new(id: Integer) }.to raise_error(ArgumentError, /id: Integer is not an adornment-api parameter annotation/)
      end

      it "checks only definitions that take a Params; an unannotated redefinition is re-checked when the app is built" do
        out = echo
        klass = endpoint("RedefinedEndpoint") do
          Get "/r"
          Output out
          Params id: Query[Integer]
          def r(id:) = { got: id }
        end
        expect { klass.class_eval { def r(id:, extra:) = { got: id } } }.not_to raise_error # keeps the annotations
        expect(registry_problems { build(klass) }).to eq(["RedefinedEndpoint#r: keyword(s) extra: not declared in Params"])
      end

      it "checks the signature against Params" do
        expect { endpoint { Params id: Path[Integer]; def a(id:, page: 1) = nil } }
          .to raise_error(Adornment::DefinitionError, /#a: keyword\(s\) page: not declared in Params/) { |e| expect(e.cause).to be_a(R::SignatureError) }
        expect { endpoint { Params id: Path[Integer], x: Query[Integer]; def a(id:) = nil } }
          .to raise_error(Adornment::DefinitionError, /Params declares x:/)
        expect { endpoint { Params id: Path[Integer]; def a(pos, id:) = nil } }
          .to raise_error(Adornment::DefinitionError, /positional parameter pos/)
        expect { endpoint { Params(); def a(**opts) = nil } }.to raise_error(Adornment::DefinitionError, /keyword rest/)
        expect { endpoint { Params(); def a(&) = nil } }.to raise_error(Adornment::DefinitionError, /block parameter/)
        expect { endpoint { Params a: Query[Integer]; Params a: Query[String] } }.to raise_error(Adornment::DuplicateAnnotation)
      end

      it "rejects Body with Form or Upload, duplicate wire names per source and model field collisions" do
        expect { R::Params.new(a: Body[ItemIn], b: Form[String]) }.to raise_error(ArgumentError, %r{Body and Form/Upload})
        expect { R::Params.new(a: Body[ItemIn], f: Upload) }.to raise_error(ArgumentError, %r{Body and Form/Upload})
        expect { R::Params.new(x_trace: Header[String], t: Header[String, alias: "X-Trace"]) }
          .to raise_error(ArgumentError, /x_trace:, t: all read the header name "HTTP_X_TRACE"/)
        expect { R::Params.new(a: Query[String], b: Query[String, alias: "a"]) }.to raise_error(ArgumentError, /a:, b: all read the query name "a"/)
        expect { R::Params.new(filters: Query[FiltersIn], limit: Query[Integer]) }
          .to raise_error(ArgumentError, /filters: \(field limit\), limit: all read the query name "limit"/)
        expect { R::Params.new(a: Body[ItemIn], b: Body[ItemIn, alias: "a"]) }.to raise_error(ArgumentError, /the body key "a"/)
        expect { R::Params.new(a: Query[String], b: Header[String, alias: "a"], c: Cookie[String, alias: "a"]) }.not_to raise_error
      end
    end

    describe "boot errors" do
      def problems_for(&)
        registry_problems { build(endpoint("BadEndpoint", &)) }
      end

      it "fails actions with parameters but no Params, without evaluating their defaults" do
        load fixture("keyword_defaults_endpoint.rb")
        expect(registry_problems { build(KeywordDefaultsEndpoint) })
          .to eq(["KeywordDefaultsEndpoint#show: its keyword parameters id:, page:, trap: have no Params declaration"])
      ensure
        Adornment.unregister(KeywordDefaultsEndpoint) if defined?(KeywordDefaultsEndpoint)
        Object.send(:remove_const, :KeywordDefaultsEndpoint) if defined?(KeywordDefaultsEndpoint)
      end

      it "allows zero-parameter actions without Params" do
        status_out = Models.build(status: String)
        app = app_for do
          Get "/health"
          Output status_out
          def health = { status: "ok" }
        end
        expect(body_of(request(app, :get, "/health"))).to eq("status" => "ok")
      end

      it "checks Path declarations against the route template, both ways" do
        expect(problems_for do
          Get "/a/{id}"
          Output nil
          Params other: Path[Integer]
          def a(other:) = nil
        end).to include(a_string_matching(%r{BadEndpoint#a: the route template /a/\{id\} has \{id\} but the Path parameters are other:}))
        expect(problems_for do
          Get "/a/{id}"
          Output nil
          def a = nil
        end).to include(a_string_ending_with("has {id} but the Path parameters are none"))
      end

      it "checks types per kind and rejects whole-model defaults for flattened models" do
        problems = problems_for do
          Get "/a"
          Output nil
          Params a: Query[Adornment::Model::Map[String, Integer], default: {}], b: Query[Optional[FiltersIn], default: nil], c: Cookie[List[String]]
          def a(a:, b:, c:) = nil
        end
        expect(problems).to include(a_string_matching(/a: Query\[T\] needs a scalar, a list of scalars/),
                                    a_string_matching(/b: a Query model cannot be Optional/),
                                    a_string_matching(/b: default: does not apply to a Query model/),
                                    a_string_matching(/c: Cookie\[T\] needs a scalar or a model/))
      end

      describe "the fields of a flattened model" do
        let(:city) { stub_const("CityIn", Models.build(name: String)) }
        let(:union) { Adornment::Model::AnyOf }
        let(:map) { Adornment::Model::Map[String, String] }

        # The problems of an action that reads a model with these fields through one marker.
        def problems_of(marker, model = nil, **fields)
          model = stub_const("FlatIn", model || Models.build(**fields))
          problems_for do
            Post "/a"
            Output nil, status: 204
            Params data: marker[model]
            def a(data:) = nil
          end
        end

        def refusal(source, field, allowed)
          "BadEndpoint#a: data: #{source}[FlatIn] cannot read its field #{field}: the field of a #{source} model is #{allowed}, " \
            "and in an AnyOf or a mode: :strict model text is only a String"
        end

        it "are values a form can carry, optional ones too" do
          allowed = "a scalar or a list of scalars"
          expect(problems_of(R::Parameters::Form, name: String, city: city, home: Models.opt(city), tags: map, cities: R::List[city],
                                                  either: union[Integer, city], flags: R::List[union[Integer, R::Boolean]]))
            .to eq(%w[city home tags cities either flags].map { |field| refusal("Form", field, allowed) })
        end

        it "are values a header can carry" do
          allowed = "a scalar or a list of scalars"
          expect(problems_of(R::Parameters::Header, ids: R::List[Integer], city: city, tags: map, cities: R::List[city]))
            .to eq(%w[city tags cities].map { |field| refusal("Header", field, allowed) })
        end

        it "are values a cookie can carry, which has no lists" do
          allowed = "a scalar"
          expect(problems_of(R::Parameters::Cookie, name: String, ids: R::List[Integer], city: city, tags: map))
            .to eq(%w[ids city tags].map { |field| refusal("Cookie", field, allowed) })
        end

        it "are values a query can carry, which has objects but no lists of them" do
          allowed = "a scalar, a list of scalars, a model or a Map"
          expect(problems_of(R::Parameters::Query, city: city, tags: map, either: union[Integer, city],
                                                   cities: R::List[city], number: union[Integer, R::Boolean]))
            .to eq(%w[cities number].map { |field| refusal("Query", field, allowed) })
        end

        it "are Strings in a strict model, which converts no text" do
          model = strict(name: String, note: R::Optional[String], names: R::List[String], any: ANY, either: union[Integer, String],
                         count: Integer, price: Float, on: R::Boolean, day: Date, at: Time, kind: Symbol, ids: R::List[Integer])
          { Form: "a scalar or a list of scalars", Header: "a scalar or a list of scalars" }.each do |source, allowed|
            expect(problems_of(R::Parameters.const_get(source), model))
              .to eq(%w[count price on day at kind ids].map { |field| refusal(source, field, allowed) })
          end
          expect(problems_of(R::Parameters::Cookie, strict(name: String, count: Integer))).to eq([refusal("Cookie", "count", "a scalar")])
        end

        it "are looked at inside the objects of a query, where each class has its own mode" do
          exact = strict(name: String, size: Integer)
          tree = stub_const("TreeIn", Class.new { include Adornment::Model[] })
          tree.Field(R::List[tree], default: [])
          tree.attr_reader(:children)
          tree.Field(union[Integer, R::Boolean], default: 1)
          tree.attr_reader(:rank)
          fields = { exact: exact, by_name: Adornment::Model::Map[String, R::List[exact]], tree: tree, either: union[exact, tree], loose: city }
          allowed = "a scalar, a list of scalars, a model or a Map"
          expect(problems_of(R::Parameters::Query, **fields))
            .to eq(%w[exact.size by_name.size tree.rank either].map { |field| refusal("Query", field, allowed) })
          expect(problems_of(R::Parameters::Query, strict(city: city, tags: map, by_id: Adornment::Model::Map[Integer, String],
                                                          counts: Adornment::Model::Map[String, Integer])))
            .to eq(%w[by_id counts].map { |field| refusal("Query", field, allowed) })
        end

        it "are left to a class with a validate of its own, which may convert the text" do
          model = stub_const("FlatIn", Models.build(city: city))
          model.define_singleton_method(:validate) { |input| super(input.merge("city" => JSON.parse(input["city"]))) }
          app = app_for do
            Post "/a"
            Output CityIn
            Params data: Form[model]
            def a(data:) = data.city
          end
          sent = { "CONTENT_TYPE" => "application/x-www-form-urlencoded", input: URI.encode_www_form(city: '{"name":"Kyiv"}') }
          expect(body_of(request(app, :post, "/a", env: sent))).to eq("name" => "Kyiv")
        end

        it "are checked in a dependency's model" do
          model = stub_const("FlatIn", Models.build(city: city))
          address = stub_const("Address", Class.new { include R::Deps[] })
          address.class_eval do
            Params data: R::Parameters::Form[model]
            def initialize(data:) = nil
          end
          expect(problems_for do
            Post "/a"
            Output nil, status: 204
            Params address: Dep[address]
            def a(address:) = nil
          end).to contain_exactly(a_string_including("Address#initialize: data: Form[FlatIn] cannot read its field city: "))
        end

        it "may be a union with a String, which reads the text" do
          model = stub_const("FlatIn", Models.build(either: union[Integer, String, city], many: R::List[union[String, city]]))
          out = echo
          app = app_for do
            Post "/a"
            Output out
            Params data: Form[model]
            define_method(:a) { |data:| { got: data.to_h } }
          end
          expect(body_of(request(app, :post, "/a", env: form("either=5&many=x&many=y")))).to eq("got" => { "either" => "5", "many" => %w[x y] })
        end

        it "may be a lax model in a strict one, and a class inside itself" do
          tree = stub_const("TreeIn", Class.new { include Adornment::Model[] })
          tree.Field(Integer)
          tree.attr_reader(:rank)
          tree.Field(R::List[tree], default: [])
          tree.attr_reader(:children)
          model = stub_const("FlatIn", strict(tree: tree))
          out = echo
          app = app_for do
            Get "/a"
            Output out
            Params data: Query[model]
            define_method(:a) { |data:| { got: data.to_h } }
          end
          expect(body_of(request(app, :get, "/a?tree[rank]=1&tree[children][][rank]=2")))
            .to eq("got" => { "tree" => { "rank" => 1, "children" => [{ "rank" => 2, "children" => [] }] } })
        end
      end

      it "says what is wrong with a model it cannot read, in a list too" do
        broken = stub_const("BrokenIn", Class.new { include Adornment::Model[] })
        %i[x y].each do |name|
          broken.Field(String, key: "a")
          broken.attr_reader(name)
        end
        problems = problems_for do
          Post "/one"
          Output nil, status: 204
          Params page: Query[broken], item: Body[broken]
          def one(page:, item:) = nil

          Post "/many"
          Output nil, status: 204
          Params items: Body[List[broken]]
          def many(items:) = nil
        end
        expect(problems).to contain_exactly('BadEndpoint#one: page: BrokenIn: fields x, y are all written "a"',
                                            'BadEndpoint#one: item: BrokenIn: fields x, y are all written "a"',
                                            'BadEndpoint#many items: BrokenIn: fields x, y are all written "a"')
      end
    end

    it "registers metadata without source files" do
      out = echo
      klass = endpoint("EvalEndpoint")
      stub_const("EvalOut", out)
      klass.class_eval(<<~RUBY, "(no file)", 1)
        Get "/e/{id}"
        Output EvalOut
        Params id: Adornment::API::Parameters::Path[Integer]
        def show(id:) = { got: id }
      RUBY
      expect(body_of(request(build(klass), :get, "/e/9"))).to eq("got" => 9)
    end

    it "reads actions of endpoint classes built inside a method, and namespaced constants" do
      load fixture("factory_endpoint.rb")
      load fixture("namespaced_endpoint.rb")
      made = FactoryEndpoints.build
      stub_const("MadeEndpoint", made)
      expect(body_of(request(build(made), :get, "/made/4"))).to eq("id" => 4)
      expect(body_of(request(build(NamespacedFixture::NotesEndpoint), :post, "/notes", json: { text: "t" }))).to eq("text" => "t")
    ensure
      Object.send(:remove_const, :FactoryEndpoints) if defined?(FactoryEndpoints)
      Object.send(:remove_const, :NamespacedFixture) if defined?(NamespacedFixture)
    end
  end
end
