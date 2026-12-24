# frozen_string_literal: true

require "json_schemer"

# What the document says about responses, request bodies, parameters and JSON:API resources in the
# application's own words.
module DescriptionsSpec
  include Adornment::API::Parameters

  RSpec.describe "descriptions in the document" do
    let(:item) { Models.build(id: Integer) }

    before { stub_const("Item", item) }

    def responses(app, path = "/x", verb = "get") = app.openapi.dig("paths", path, verb, "responses")

    def component(app, name) = app.openapi["components"]["schemas"].fetch(name)

    # One GET /x that may raise `errors`.
    def raising(*errors, output: { status: 200 }, **config)
      build(endpoint do
        Get "/x"
        Output Item, **output
        Raises errors
        def x = nil
      end, **config)
    end

    describe "of a response" do
      it "is the Output's, one per status, or the status's reason phrase" do
        app = build(endpoint do
          Get "/x"
          Output Item, description: "The item, with its *current* price"
          Output nil, status: 204, description: "Nothing on sale"
          Output Item, status: 202
          def x = nil
        end)
        expect(responses(app).slice("200", "202", "204").transform_values { |response| response["description"] })
          .to eq("200" => "The item, with its *current* price", "202" => "Accepted", "204" => "Nothing on sale")
        problems = registry_problems { raising(output: { description: :text }) }
        expect(problems).to contain_exactly("TestEndpoint#x: Output description: must be a String, got :text")
      end

      it "is the error's, given in brackets: its own, not a subclass's" do
        stub_const("SoldOut", Class.new(R::HTTPError[status: 409, description: "Fewer items left than ordered"]))
        stub_const("Closed", Class.new(SoldOut[status: 410]))
        stub_const("Moved", Class.new(R::HTTPError[status: 404]) { def self.description = "Moved, #{title.downcase}" })
        %i[default json_api].each do |format|
          documented = responses(raising(SoldOut, Closed, Moved, error_renderer: format))
          described = documented.transform_values { |response| response["description"] }
          expect(described)
            .to eq("200" => "OK", "404" => "Moved, not found", "409" => "Fewer items left than ordered", "410" => "Gone", "500" => "Internal Server Error")
        end
        expect([SoldOut.description, Closed.description, R::HTTPError.description]).to eq(["Fewer items left than ordered", nil, nil])
        expect { R::HTTPError[status: 409, description: ""] }.to raise_error(ArgumentError, "HTTPError[...] description: must be a non-empty String, got \"\"")
        stub_const("Broken", Class.new(R::HTTPError[status: 400]) { def self.description = :text })
        expect(registry_problems { raising(Broken) }).to contain_exactly("TestEndpoint#x: Broken.description must be a non-empty String, got :text")
      end

      it "lists the errors that share a status by their codes, when one of them is described" do
        stub_const("SoldOut", Class.new(R::HTTPError[status: 409, description: "Fewer left:\norder less"]))
        stub_const("Taken", Class.new(R::HTTPError[status: 409, title: "Name taken"]))
        stub_const("Busy", Class.new(R::HTTPError[status: 409]))
        expect(responses(raising(SoldOut, Taken))["409"]["description"]).to eq("- `sold_out`: Fewer left:\n  order less\n- `taken`: Name taken")
        expect(responses(raising(Taken, Busy))["409"]["description"]).to eq("Conflict")
      end

      it "keeps the texts of an Output and of the errors that share its status" do
        stub_const("SoldOut", Class.new(R::HTTPError[status: 409, description: "Fewer left"]))
        stub_const("Taken", Class.new(R::HTTPError[status: 409]))
        text = -> (error, **output) { responses(raising(error, output: { status: 409, **output }))["409"]["description"] }
        expect([text.call(SoldOut, description: "The item as it is"), text.call(SoldOut), text.call(Taken, description: "The item as it is"), text.call(Taken)])
          .to eq(["The item as it is\n\nFewer left", "Fewer left", "The item as it is", "Conflict"])
      end
    end

    describe "of a request body" do
      it "is the Body's, on the request body as well as in its schema" do
        app = build(endpoint do
          Post "/x"
          Output nil, status: 204
          Params item: Body[Item, description: "The item to add"]
          def x(item:) = nil

          Post "/y"
          Output nil, status: 204
          Params item: Body[Item]
          def y(item:) = nil
        end)
        described, plain = %w[/x /y].map { |path| app.openapi.dig("paths", path, "post", "requestBody") }
        expect([described["description"], described.dig("content", "application/json", "schema", "description")]).to eq(["The item to add"] * 2)
        expect(plain).not_to have_key("description")
      end
    end

    describe "of a model" do
      it "is on each parameter that a query model's fields become" do
        stub_const("Filter", Class.new do
          include Adornment::Model[]

          Field R::Optional[String], default: nil, description: "Text to find", deprecated: true, examples: ["lamp"]
          attr_reader :q

          Field Integer, default: 1
          attr_reader :page
        end)
        app = build(endpoint do
          Get "/x"
          Output nil, status: 204
          Params filter: Query[Filter], limit: Query[Integer, description: "Page size", deprecated: true]
          def x(filter:, limit:) = nil
        end)
        q, page, limit = app.openapi.dig("paths", "/x", "get", "parameters")
        [[q, "Text to find"], [limit, "Page size"]].each do |parameter, text| # as a parameter of its own says it
          expect(parameter).to include("description" => text, "deprecated" => true)
          expect([parameter["schema"]["description"], parameter["schema"].key?("deprecated")]).to eq([text, false])
        end
        expect(q["schema"]["examples"]).to eq(["lamp"])
        expect(page.keys & %w[description deprecated]).to eq([])
      end

      it "is on the body of a form that one model is" do
        stub_const("Login", Class.new do
          include Adornment::Model[description: "Who signs in"]

          Field String, description: "E-mail address"
          attr_reader :name
        end)
        app = build(endpoint do
          Post "/x"
          Output nil, status: 204
          Params login: Form[Login]
          def x(login:) = nil

          Post "/y"
          Output nil, status: 204
          Params login: Form[Login], code: Form[Integer]
          def y(login:, code:) = nil
        end)
        one, both = %w[/x /y].map { |path| component(app, app.openapi.dig("paths", path, "post", "requestBody", "content").values[0]["schema"]["$ref"].split("/").last) }
        expect([one["description"], one["properties"]["name"]["description"]]).to eq(["Who signs in", "E-mail address"])
        expect([both["description"], both["properties"]["name"]["description"]]).to eq([nil, "E-mail address"]) # the form is more than a Login
      end

      describe "JSON:API resource" do
        before do
          stub_const("Writer", Class.new do
            include Adornment::Model[]
            include Adornment::API::JSONAPI::Resource[type: "writers"]

            Field String, description: "The writer's slug", examples: ["ann"]
            attr_reader :id

            Field String
            attr_reader :name
          end)
          stub_const("Post", Class.new do
            include Adornment::Model[description: "A post of the blog"]
            include Adornment::API::JSONAPI::Resource[type: "posts"]

            Field Integer, title: "Number", description: "The post's number", examples: [7], deprecated: true
            attr_reader :id

            Field Writer, title: "By", description: "Who wrote it", deprecated: true
            attr_reader :writer

            Field R::List[Writer], default: []
            attr_reader :editors
          end)
        end

        let(:app) do
          build(endpoint do
            Post "/x"
            Output R::JSONAPI[::Post], status: 201
            Params post: Body[R::JSONAPI[::Post]]
            def x(post:) = nil
          end)
        end

        it "is on the resource, its id and its relationships, in the response" do
          post = component(app, "PostResource")
          expect(post["description"]).to eq("A post of the blog")
          expect(post["properties"]["id"]).to eq("type" => "string", "title" => "Number", "description" => "The post's number", "examples" => ["7"], "deprecated" => true)
          expect(post["properties"]["relationships"]["properties"]["writer"]).to include("title" => "By", "description" => "Who wrote it", "deprecated" => true)
          expect(post["properties"]["relationships"]["properties"]["editors"].keys).to contain_exactly("type", "properties", "required", "additionalProperties")
          writer = component(app, "WriterResource")
          expect([writer["properties"]["id"], writer.key?("description")]).to eq([{ "type" => "string", "description" => "The writer's slug", "examples" => ["ann"] }, false])
        end

        it "is there in the request, beside what the document says of a relationship itself" do
          data = component(app, "PostRequestDocument")["properties"]["data"]
          expect(data["description"]).to eq("A post of the blog")
          expect(data["properties"]["id"]).to include("description" => "The post's number", "examples" => ["7"], "deprecated" => true)
          writer, editors = data["properties"]["relationships"]["properties"].values_at("writer", "editors")
          expect(writer).to include("title" => "By", "deprecated" => true, "description" => a_string_matching(/\AWho wrote it\n\nA linked resource is read from `included`/))
          expect(editors["description"]).to start_with("A linked resource is read from `included`")
        end

        it "leaves the document valid" do
          expect(JSONSchemer.openapi(app.openapi).validate.map { |error| error["error"] }).to eq([])
        end
      end
    end
  end
end
