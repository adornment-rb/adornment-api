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

    describe "Output OneOf[A, B]" do
      it "renders with the first schema that accepts the value, and 500s when none does" do
        stub_const("CatOut", Models.build(kind: String, meows: Integer))
        stub_const("DogOut", Models.build(kind: String, barks: R::Boolean))
        app = build(endpoint do
          Get "/pets/{name}"
          Output R::OneOf[CatOut, DogOut]
          Params name: Path[String]
          define_method(:show) do |name:|
            { "tom" => { kind: "cat", meows: 3 }, "rex" => { kind: "dog", barks: true } }.fetch(name, { kind: "fish" })
          end
        end)
        expect(body_of(request(app, :get, "/pets/tom"))).to eq("kind" => "cat", "meows" => 3)
        expect(body_of(request(app, :get, "/pets/rex"))).to eq("kind" => "dog", "barks" => true)
        errors = StringIO.new
        expect(request(app, :get, "/pets/nemo", env: { "rack.errors" => errors }).status).to eq(500)
        expect(errors.string).to include("none of 2 OneOf schemas")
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
        Output R::OneOf[out]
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
        "BadOutputEndpoint#e: OneOf takes at least two schemas",
        "BadOutputEndpoint#f: Output status must be an Integer in 100..599, got 99"
      )
      # rejected where it is declared, with Ruby's own message from Output#initialize
      expect { endpoint("MapEndpoint") { Output 200 => out } }
        .to raise_error(ArgumentError, /wrong number of arguments/)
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
