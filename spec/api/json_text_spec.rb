# frozen_string_literal: true

# A gem may read JSON bodies and write JSON responses in one step (`Model.json_reader`, `Model.json_writer`;
# adornment-model-native does it in Rust). The ones here are fakes: they know the texts and outputs they are
# told, and give up on every other.
module JSONTextSpec
  class ItemIn
    include Adornment::Model[]

    Field String, max_length: 5
    attr_reader :item_name
  end

  class ItemOut
    include Adornment::Model[]

    Field String
    attr_reader :item_name
  end

  class Sent
    include Adornment::API::Deps[]

    Params item: Body[ItemIn]
    def initialize(item:) = (@item = item)
    attr_reader :item
  end

  class ItemEndpoint
    include Adornment::API::Endpoint

    Post "/items"
    Output ItemOut
    Params item: Body[ItemIn]
    def create(item:) = { item_name: item.item_name }

    Post "/embedded"
    Output ItemOut
    Params item: Body[ItemIn, embed: true]
    def embedded(item:) = { item_name: item.item_name }

    Post "/pair"
    Output ItemOut
    Params first: Body[ItemIn], second: Body[ItemIn]
    def pair(first:, second:) = { item_name: first.item_name + second.item_name }

    Post "/dependency"
    Output ItemOut
    Params sent: Dep[Sent]
    def dependency(sent:) = { item_name: sent.item.item_name }

    Post "/form"
    Output ItemOut
    Params item: Form[ItemIn]
    def form(item:) = { item_name: item.item_name }

    Post "/list"
    Output [ItemOut]
    Params names: Body[List[String]]
    def list(names:) = names.map { |name| { item_name: name } }

    Get "/no-list"
    Output [ItemOut]
    def no_list = {}
  end

  RSpec.describe "JSON read and written in one step" do
    # What a gem sets: `build` notes its arguments, `read` and `write` note what they are asked.
    def fake(method, answers)
      built = []
      asked = []
      gem = Object.new
      gem.define_singleton_method(:build) do |klass, casing|
        built << [klass, casing]
        Object.new.tap { |each| each.define_singleton_method(method) { |given| asked << given; answers[given] } }
      end
      [gem, built, asked]
    end

    def app(**config) = Class.new(R::App[strict: false, openapi_url: nil, **config]) { mount ItemEndpoint }.new

    def post(app, path, body, type = "application/json")
      response = request(app, :post, path, env: { input: body, "CONTENT_TYPE" => type })
      [response.status, response.body]
    end

    it "gives the action the instance the reader returns, and reads what it gives up on as always" do
      instance = ItemIn.validate({ "item_name" => "read" })
      reader, built, asked = fake(:read, "known" => instance)
      allow(Adornment::Model).to receive_messages(json_reader: reader, json_writer: nil)
      api = app
      expect(built).to all(eq([ItemIn, :declared]))
      expect(%w[/items /dependency].map { |path| post(api, path, "known") }).to eq([[200, '{"item_name":"read"}']] * 2)
      expect(post(api, "/items", '{"item_name":"x"}')).to eq([200, '{"item_name":"x"}'])
      expect(post(api, "/items", '{"item_name":"too long"}').first).to eq(422)
      expect(post(api, "/items", "{").last).to include("json_invalid")
      expect(asked).to eq(["known", "known", '{"item_name":"x"}', '{"item_name":"too long"}', "{"])
    end

    it "asks the reader only for a whole JSON body that is one model" do
      reader, _built, asked = fake(:read, {})
      allow(Adornment::Model).to receive_messages(json_reader: reader, json_writer: nil)
      api = app
      expect(post(api, "/embedded", '{"item":{"item_name":"a"}}')).to eq([200, '{"item_name":"a"}'])
      expect(post(api, "/pair", '{"first":{"item_name":"a"},"second":{"item_name":"b"}}')).to eq([200, '{"item_name":"ab"}'])
      expect(post(api, "/form", "item_name=a", "application/x-www-form-urlencoded")).to eq([200, '{"item_name":"a"}'])
      expect(post(api, "/list", '["a"]')).to eq([200, '[{"item_name":"a"}]'])
      expect([post(api, "/items", ""), post(api, "/items", "known", "text/plain")].map(&:first)).to eq([422, 422])
      expect(asked).to be_empty
    end

    it "checks the instance with the validation plugins" do
      reader, = fake(:read, "known" => ItemIn.validate({ "item_name" => "read" }))
      allow(Adornment::Model).to receive_messages(json_reader: reader, json_writer: nil)
      plugin = Module.new do
        def self.compile(parameter)
          return unless parameter.type == ItemIn

          taken = Adornment::API::Schema::Issue.new(type: "taken", path: ["item_name"], message: "Taken", input: "read")
          -> (item) { [taken] if item.item_name == "read" }
        end
      end
      status, body = post(app(validators: [plugin]), "/items", "known")
      expect([status, JSON.parse(body)["detail"]]).to eq([422, [{ "loc" => %w[body item_name], "msg" => "Taken", "type" => "taken" }]])
    end

    it "sends the text the writer returns, and writes what it gives up on as always" do
      writer, built, asked = fake(:write, { item_name: "a" } => '{"written":1}')
      allow(Adornment::Model).to receive_messages(json_reader: nil, json_writer: writer)
      api = app
      expect(built).to all(eq([ItemOut, :declared]))
      expect(post(api, "/items", '{"item_name":"a"}')).to eq([200, '{"written":1}'])
      expect(post(api, "/items", '{"item_name":"b"}')).to eq([200, '{"item_name":"b"}'])
      expect(asked).to eq([{ item_name: "a" }, { item_name: "b" }])
      expect(request(api, :post, "/items", json: { item_name: "a" })["content-type"]).to eq("application/json")
    end

    it "joins the texts of a list, unless the writer gives up on one or the output is no Array" do
      writer, = fake(:write, { item_name: "a" } => "1", { item_name: "b" } => "2")
      allow(Adornment::Model).to receive_messages(json_reader: nil, json_writer: writer)
      api = app
      expect(["[]", '["a","b"]', '["a","c"]'].map { |names| post(api, "/list", names).last }).to eq(["[]", "[1,2]", '[{"item_name":"a"},{"item_name":"c"}]'])
      expect(request(api, :get, "/no-list").status).to eq(500)
    end

    it "gives both the casing of the app" do
      (reader, read, asked), (writer, written) = fake(:read, {}), fake(:write, {})
      allow(Adornment::Model).to receive_messages(json_reader: reader, json_writer: writer)
      expect(post(app(casing: :camel), "/items", '{"itemName":"a"}')).to eq([200, '{"itemName":"a"}'])
      expect([read.uniq, written.uniq, asked]).to eq([[[ItemIn, :camel]], [[ItemOut, :camel]], ['{"itemName":"a"}']])
    end
  end
end
