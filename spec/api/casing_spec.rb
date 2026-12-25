# frozen_string_literal: true

# Key casing: `App[casing:]`, `Output ..., casing:` and `Body[..., casing:]`.
module CasingSpec
  include Adornment::API::Parameters

  Map = Adornment::Model::Map
  List = Adornment::Model::List
  Key = Adornment::Model::Key

  class AddressIn
    include Adornment::Model[extra: :forbid]

    Field String, min_length: 2
    attr_reader :line_one

    Field String
    attr_reader :zip_code
  end

  class UserIn
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :full_name

    Field Map[String, AddressIn], default: {}
    attr_reader :addresses
  end

  # Extra keys ignored: a renamed field's Ruby name is dropped, other keys pass to the model.
  class LooseIn
    include Adornment::Model[]

    Field String, default: "none"
    attr_reader :full_name
  end

  class UserOut
    include Adornment::Model[]

    Field String
    attr_reader :full_name

    Field Map[String, AddressIn], default: {}
    attr_reader :addresses

    Field String, key: "ID"
    attr_reader :user_id
  end

  class FlagsOut
    include Adornment::Model[]

    Field Map[Key[String, in: %w[dark_mode beta_access]], R::Boolean]
    attr_reader :feature_flags
  end

  class AnyOut
    include Adornment::Model[]

    Field R::Any
    attr_reader :data_blob

    Field Map[Integer, Integer]
    attr_reader :scores
  end

  class TagOut
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "tags"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :tag_name
  end

  class PostOut
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "posts"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :post_title

    Field AddressIn # a complex attribute: its members are named in the casing too
    attr_reader :home_address

    Field Optional[List[TagOut]], default: nil
    attr_reader :related_tags
  end

  class Conflict < Adornment::API::HTTPError[status: 409, code: "conflict"]; end

  class SlowDown < Adornment::API::HTTPError[status: 429, code: "slow_down"]
    Field Integer
    attr_reader :retry_after
  end

  ANN = { "fullName" => "Ann", "addresses" => { "homeOffice" => { "lineOne" => "Main 1", "zipCode" => "123" } } }.freeze

  RSpec.describe R::Casing do
    it "converts names between the styles" do
      expect(%i[snake camel pascal kebab].map { |style| R::Casing.convert("home_office_2", style) })
        .to eq(%w[home_office_2 homeOffice2 HomeOffice2 home-office-2])
      expect(%w[homeOffice HomeOffice home-office HTTPServer line1].map { |name| R::Casing.convert(name, :snake) })
        .to eq(%w[home_office home_office home_office http_server line1])
    end

    it "rejects an unknown style where it is declared" do
      expect { R::App[casing: :camelCase] }.to raise_error(ArgumentError, /casing: must be one of :declared, :snake, :camel/)
      expect { Body[UserIn, casing: :lower] }.to raise_error(ArgumentError, /casing: must be one of/)
    end

    describe "with App[casing: :camel]" do
      def users
        endpoint("NamesUsers") do
          Post "/users"
          Output UserOut, status: 201
          Params user: Body[UserIn]
          def create(user:) = { full_name: user.full_name, addresses: user.addresses, user_id: "u1" }

          Post "/loose"
          Output UserOut
          Params user: Body[LooseIn]
          def loose(user:) = UserOut.new(full_name: user.full_name, user_id: "u2")

          Post "/many"
          Output [UserOut]
          Params users: Body[List[UserIn]]
          def many(users:) = users.map { |user| { full_name: user.full_name, user_id: "u" } }

          Post "/embedded"
          Output UserOut
          Params home_address: Body[AddressIn], billing_address: Body[AddressIn, alias: "billing"]
          def embedded(home_address:, billing_address:)
            UserOut.new(full_name: "E", addresses: { "home" => home_address, "billing" => billing_address }, user_id: "e")
          end
        end
      end

      let(:app) { build(users, casing: :camel) }

      it "reads bodies and writes responses in camelCase, map keys included; a field's own key stays" do
        response = request(app, :post, "/users", json: ANN)
        expect(response.status).to eq(201)
        expect(body_of(response)).to eq(ANN.merge("ID" => "u1"))
      end

      it "locates validation errors in the input as it was sent" do
        sent = { "fullName" => "Ann", "addresses" => { "homeOffice" => { "lineOne" => "M" } } }
        expect(body_of(request(app, :post, "/users", json: sent))["detail"].map { |d| [d["loc"], d["type"]] })
          .to contain_exactly([%w[body addresses homeOffice lineOne], "string_too_short"], [%w[body addresses homeOffice zipCode], "missing"])
        expect(body_of(request(app, :post, "/users", json: { "fullName" => "A", "zip" => 1 }))["detail"].map { |d| d["loc"] })
          .to eq([%w[body zip]])
      end

      it "treats a renamed field's Ruby name as an undeclared key" do
        detail = body_of(request(app, :post, "/users", json: { "full_name" => "Ann" }))["detail"]
        expect(detail.map { |d| [d["loc"], d["type"]] }).to contain_exactly([%w[body full_name], "extra_forbidden"], [%w[body fullName], "missing"])
        expect(body_of(request(app, :post, "/loose", json: { "full_name" => "Ann" }))["fullName"]).to eq("none")
        expect(body_of(request(app, :post, "/loose", json: { "fullName" => "Ann", "other" => 1 }))["fullName"]).to eq("Ann")
      end

      it "answers 422 for two map keys that are one key in Ruby" do
        address = { "lineOne" => "Ma", "zipCode" => "1" }
        sent = { "fullName" => "Ann", "addresses" => { "homeOffice" => address, "home_office" => address } }
        detail = body_of(request(app, :post, "/users", json: sent))["detail"]
        expect(detail.map { |d| [d["loc"], d["type"]] }).to eq([[["body", "addresses", "home_office", "[key]"], "duplicate_key"]])
      end

      it "reads lists of models, locating errors by index" do
        sent = [{ "fullName" => "A" }, { "fullName" => "B", "addresses" => { "x" => { "lineOne" => "1", "zipCode" => "2" } } }]
        detail = body_of(request(app, :post, "/many", json: sent))["detail"]
        expect(detail.map { |d| d["loc"] }).to eq([["body", 1, "addresses", "x", "lineOne"]])
        expect(body_of(request(app, :post, "/many", json: sent.first(1)))).to eq([{ "fullName" => "A", "addresses" => {}, "ID" => "u" }])
      end

      it "names embedded body keys in the style, unless they have an alias" do
        address = { "lineOne" => "Ma", "zipCode" => "1" }
        response = request(app, :post, "/embedded", json: { "homeAddress" => address, "billing" => address })
        expect(body_of(response)["addresses"]).to eq("home" => address, "billing" => address)
        ref = app.openapi.dig("paths", "/embedded", "post", "requestBody", "content", "application/json", "schema", "$ref")
        expect(app.openapi.dig("components", "schemas", ref.split("/").last, "required")).to eq(%w[homeAddress billing])
      end

      it "documents the style in OpenAPI: properties, required names and map keys" do
        schemas = app.openapi.dig("components", "schemas")
        expect(schemas.dig("CasingSpec.UserIn", "properties").keys).to eq(%w[fullName addresses])
        expect(schemas.dig("CasingSpec.UserIn", "required")).to eq(%w[fullName])
        expect(schemas.dig("CasingSpec.UserOut", "required")).to eq(%w[fullName addresses ID])
        expect(schemas.dig("CasingSpec.UserOut", "properties", "addresses", "propertyNames"))
          .to eq("type" => "string", "pattern" => R::Casing::PATTERNS.fetch(:camel))
        expect(schemas.keys.grep(/Camel|Declared/)).to eq([])
        expect(request(app, :get, "/openapi.json").status).to eq(200)
      end
    end

    describe "Output and Body casing:" do
      def styled
        endpoint("NamesStyled") do
          Get "/kebab"
          Output UserOut, casing: :kebab
          def kebab = UserOut.new(full_name: "K", addresses: { "home_office" => AddressIn.new(line_one: "x1", zip_code: "1") }, user_id: "k")

          Get "/pascal"
          Output UserOut, casing: :pascal
          def pascal = { full_name: "P", user_id: "p" }

          Post "/declared"
          Output UserOut, casing: :declared
          Params user: Body[UserIn, casing: :declared]
          def declared(user:) = { full_name: user.full_name, addresses: user.addresses, user_id: "d" }

          Get "/flags"
          Output FlagsOut
          def flags = FlagsOut.new(feature_flags: { "dark_mode" => true })

          Get "/anything"
          Output AnyOut
          def anything = AnyOut.new(data_blob: { "raw_key" => AddressIn.new(line_one: "Ma", zip_code: "1") }, scores: { 1 => 2 })
        end
      end

      let(:app) { build(styled, casing: :camel) }

      it "overrides the app's style for one response or body" do
        expect(body_of(request(app, :get, "/kebab")))
          .to eq("full-name" => "K", "addresses" => { "home-office" => { "line-one" => "x1", "zip-code" => "1" } }, "ID" => "k")
        expect(body_of(request(app, :get, "/pascal"))).to eq("FullName" => "P", "Addresses" => {}, "ID" => "p")
        sent = { "full_name" => "D", "addresses" => { "home_office" => { "line_one" => "Ma", "zip_code" => "1" } } }
        expect(body_of(request(app, :post, "/declared", json: sent))).to eq(sent.merge("ID" => "d"))
        expect(request(app, :post, "/declared", json: { "fullName" => "D" }).status).to eq(422)
      end

      it "gives a model written in several styles one component per style, suffixed but for the app's" do
        schemas = app.openapi.dig("components", "schemas")
        # UserOut is never camelCase here, and UserIn has one style (declared): no suffix
        expect(schemas.keys.grep(/\ACasingSpec\.User/))
          .to contain_exactly(*%w[UserOutKebab UserOutPascal UserOutDeclared UserIn].map { |name| "CasingSpec.#{name}" })
        expect(schemas.keys).to include("CasingSpec.AddressInOutputKebab", "CasingSpec.AddressInOutputDeclared")
        expect(schemas.dig("CasingSpec.UserOutKebab", "properties").keys).to eq(%w[full-name addresses ID])
        expect(schemas.dig("CasingSpec.UserOutDeclared", "properties", "addresses")).not_to have_key("propertyNames")
        kebab = app.openapi.dig("paths", "/kebab", "get", "responses", "200", "content", "application/json", "schema")
        expect(kebab).to eq("$ref" => "#/components/schemas/CasingSpec.UserOutKebab")
      end

      it "keeps the keys of data inside Any and Integer map keys, writing a model inside Any in the style" do
        expect(body_of(request(app, :get, "/anything")))
          .to eq("dataBlob" => { "raw_key" => { "lineOne" => "Ma", "zipCode" => "1" } }, "scores" => { "1" => 2 })
      end

      it "renames the enum of constrained map keys" do
        expect(body_of(request(app, :get, "/flags"))).to eq("featureFlags" => { "darkMode" => true })
        names = app.openapi.dig("components", "schemas", "CasingSpec.FlagsOut", "properties", "featureFlags", "propertyNames")
        expect(names).to eq("type" => "string", "enum" => %w[darkMode betaAccess])
      end

      it "names a component without a suffix when the model has one style only" do
        only = endpoint("NamesOnly") do
          Get "/only"
          Output UserOut, casing: :kebab
          def only = { full_name: "O", user_id: "o" }
        end
        schemas = build(only).openapi.dig("components", "schemas")
        expect(schemas.dig("CasingSpec.UserOut", "properties").keys).to eq(%w[full-name addresses ID])
        expect(schemas.keys.grep(/Kebab/)).to eq([])
      end
    end

    it "is a definition problem where there are no model fields to name" do
      bad = endpoint("CasingBad") do
        Get "/none"
        Output nil, status: 204, casing: :camel
        def none = nil

        Get "/odd"
        Output UserOut, casing: :upper
        def odd = nil

        Get "/list"
        Output [String], casing: :camel
        def list = nil

        Get "/any"
        Output R::AnyOf[UserOut, String], casing: :camel
        def any = nil
      end
      expect(registry_problems { build(bad) }).to contain_exactly(
        "CasingBad#list: Output 200: String has no registered schema adapter",
        "CasingBad#list: Output 200: casing: applies to Model classes, not to String",
        "CasingBad#any: Output 200: String has no registered schema adapter",
        "CasingBad#any: Output 200: casing: applies to Model classes, not to String",
        "CasingBad#none: Output 204: casing: applies to JSON bodies of models, not to nil",
        "CasingBad#odd: Output 200: casing: must be one of :declared, :snake, :camel, :pascal, :kebab, got :upper"
      )
    end

    describe "JSON:API documents" do
      let(:app) do
        posts = endpoint("CasingPosts") do
          Get "/posts/{id}"
          Output R::JSONAPI[PostOut], selection: true
          Params id: Path[Integer]
          def show(id:) = { id: id, post_title: "T", home_address: { line_one: "Ma", zip_code: "1" }, related_tags: [{ id: 3, tag_name: "x" }] }
        end
        build(posts, casing: :camel)
      end

      it "name attributes, relationships, includes and sparse fieldsets in the casing" do
        body = body_of(request(app, :get, "/posts/1?include=relatedTags&fields[posts]=postTitle,homeAddress,relatedTags"))
        expect(body.dig("data", "attributes")).to eq("postTitle" => "T", "homeAddress" => { "lineOne" => "Ma", "zipCode" => "1" })
        expect(body.dig("data", "relationships").keys).to eq(["relatedTags"])
        expect(body["included"].map { |each| each["attributes"] }).to eq([{ "tagName" => "x" }])
        expect(request(app, :get, "/posts/1?fields[posts]=post_title").status).to eq(400)
      end

      it "document them in the casing" do
        schemas = app.openapi.dig("components", "schemas")
        expect(schemas.dig("CasingSpec.PostOutResource", "properties", "attributes", "properties").keys).to eq(%w[postTitle homeAddress])
        expect(schemas.dig("CasingSpec.PostOutResource", "properties", "relationships", "properties").keys).to eq(%w[relatedTags])
      end
    end

    it "locates an error the action raises in the input as sent" do
      raising = endpoint("CasingRaising") do
        Post "/users"
        Output nil, status: 204
        Raises Conflict
        Params user: Body[UserIn]
        def create(user:) = raise(Conflict.new.at(:user, :addresses, "home_office", :line_one))
      end
      sent = { "fullName" => "Ann", "addresses" => { "homeOffice" => { "lineOne" => "Ma", "zipCode" => "1" } } }
      response = request(build(raising, casing: :camel, error_renderer: :json_api), :post, "/users", json: sent)
      expect(body_of(response).dig("errors", 0, "source")).to eq("pointer" => "/addresses/homeOffice/lineOne")
    end

    it "writes and documents an error's own fields in the casing, both renderers" do
      slow = endpoint("CasingSlow") do
        Get "/slow"
        Output nil, status: 204
        Raises SlowDown
        def slow = raise(SlowDown.new(retry_after: 3))
      end
      default = build(slow, casing: :camel)
      expect(body_of(request(default, :get, "/slow"))).to eq("code" => "slow_down", "message" => "Too Many Requests", "retryAfter" => 3)
      expect(default.openapi.dig("components", "schemas", "Error_slow_down", "properties").keys).to eq(%w[code message retryAfter])
      json_api = build(slow, casing: :kebab, error_renderer: :json_api)
      expect(body_of(request(json_api, :get, "/slow")).dig("errors", 0, "meta")).to eq("retry-after" => 3)
      expect(body_of(request(build(slow), :get, "/slow"))["retry_after"]).to eq(3)
    end

    it "is a definition problem on a Query that is no model" do
      query = endpoint("CasingQuery") do
        Get "/q"
        Output nil, status: 204
        Params page: Query[Integer, casing: :camel]
        def q(page:) = nil
      end
      expect(registry_problems { build(query) }).to eq(["CasingQuery#q: page: casing: applies to Query models, not to Integer"])
    end

    it "is a definition problem for a style that does not exist, where the parameter is written" do
      expect { Query[UserIn, casing: :upper] }
        .to raise_error(ArgumentError, "Query[...] casing: must be one of :declared, :snake, :camel, :pascal, :kebab, got :upper")
    end

    it "is a definition problem for a class whose engine compiles no casings" do
      model = stub_const("EngineIn", Models.build(line_one: String))
      model.__model_compile!
      allow(Adornment::Model::Engine).to receive(:fetch).and_return(Module.new) # an engine that has none
      expect { R::ModelAdapter.new(model, casing: :camel) }
        .to raise_error(Adornment::Model::DefinitionError, /does not support casings, used by EngineIn/)
    end

    it "is a definition problem when a casing names two fields alike" do
      clash = Class.new do
        include Adornment::Model[]

        Field Integer
        attr_reader :line_1

        Field Integer
        attr_reader :line1
      end
      bad = endpoint("CasingClash") do
        Post "/clash"
        Output nil, status: 204
        Params lines: Body[clash, casing: :camel]
        def clash(lines:) = nil
      end
      expect(registry_problems { build(bad) }.join).to match(/lines: .*fields :line_1 and :line1 are both "line1" in camel casing/)

      stub_const("TakenError", Class.new(R::HTTPError[status: 409]))
      %i[line_1 line1].each do |name|
        TakenError.Field(Integer)
        TakenError.attr_reader(name)
      end
      taken = endpoint("CasingTaken") do
        Get "/taken"
        Output nil, status: 204
        Raises TakenError
        def taken = nil
      end
      expect(registry_problems { build(taken, casing: :camel) }).to contain_exactly(a_string_matching(/\ATakenError: .*fields :line_1 and :line1 are both "line1"/))
    end

    it "documents a model in one component when the style renames nothing, a list body included" do
      lists = endpoint("NamesLists") do
        Post "/one"
        Output nil, status: 204
        Params address: Body[AddressIn]
        def one(address:) = nil

        Post "/many"
        Output nil, status: 204
        Params addresses: Body[List[AddressIn]]
        def many(addresses:) = nil
      end
      app = build(lists, casing: :snake)
      expect(app.openapi.dig("components", "schemas").keys.grep(/AddressIn/)).to eq(["CasingSpec.AddressIn"])
      expect(request(app, :post, "/many", json: [{ "line_one" => "Ma", "zip_code" => "1" }]).status).to eq(204)
    end

    it "answers 500 when two map keys become one in the response's casing" do
      conflict = endpoint("CasingConflict") do
        Get "/conflict"
        Output UserOut
        def conflict
          { full_name: "C", user_id: "c", addresses: { "home_office" => AddressIn.new(line_one: "Ma", zip_code: "1"),
                                                       "homeOffice" => AddressIn.new(line_one: "Mb", zip_code: "2") } }
        end
      end
      errors = StringIO.new
      response = request(build(conflict, casing: :camel), :get, "/conflict", env: { "rack.errors" => errors })
      expect(response.status).to eq(500)
      expect(errors.string).to include("ResponseValidationError", 'map keys "home_office" and "homeOffice" are both "homeOffice" in camel casing')
    end
  end
end
