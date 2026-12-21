# frozen_string_literal: true

require "json_schemer"

# Error responses in OpenAPI come from the renderer that renders them: the documents validate,
# and every error the app answers with matches the schema documented for its status.
RSpec.describe "error responses in OpenAPI" do
  before { load File.expand_path("../fixtures/errors_endpoint.rb", __dir__) unless defined?(ErrorsFixture) }

  let(:snapshot) { File.expand_path("../fixtures/errors_openapi.json", __dir__) }
  let(:app) { ErrorsFixture::App.new }
  let(:doc) { app.openapi }

  it "matches the snapshot and is valid OpenAPI 3.1 (UPDATE_SNAPSHOTS=1 rewrites it)" do
    File.write(snapshot, "#{JSON.pretty_generate(doc)}\n") if ENV["UPDATE_SNAPSHOTS"]
    expect(JSON.generate(doc)).to eq(JSON.generate(JSON.parse(File.read(snapshot))))
    expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
  end

  it "documents each Raises entry under its status, a mapped exception as every error it may return" do
    responses = doc.dig("paths", "/orders", "post", "responses")
    expect(responses.keys).to eq(%w[201 402 409 422 500])
    expect(responses.dig("402", "content").keys).to eq(["application/vnd.api+json"])
    expect(responses.dig("402", "content", "application/vnd.api+json", "schema", "properties", "errors", "items"))
      .to eq("oneOf" => [{ "$ref" => "#/components/schemas/Error_card_declined" }, { "$ref" => "#/components/schemas/Error_payment_unavailable" }])
    expect(responses.dig("402", "headers")).to eq("Retry-After" => { "required" => false, "schema" => { "type" => "integer" } })
    expect(doc.dig("components", "schemas", "Error_out_of_stock", "properties").slice("code", "title", "meta"))
      .to eq("code" => { "const" => "out_of_stock" }, "title" => { "const" => "Out of stock" },
             "meta" => { "type" => "object", "title" => "OutOfStock", "properties" => { "sku" => { "type" => "string", "title" => "Sku" } },
                         "required" => ["sku"] })
  end

  it "answers every error with a body its documented schema accepts" do
    validator = JSONSchemer.openapi(doc)
    cases = { ["/orders?fail=stock", :post] => 409, ["/orders?fail=card", :post] => 402, ["/orders?fail=later", :post] => 402,
              ["/orders", :post, { quantity: 0 }] => 422, ["/items/2", :get] => 404 }
    cases.each do |(path, method, json), status|
      response = request(app, method, path, json: method == :post ? (json || { quantity: 1 }) : nil)
      expect(response.status).to eq(status), path
      template = path.split("?").first.sub("/items/2", "/items/{id}")
      pointer = ["paths", template, method.to_s, "responses", status.to_s, "content", "application/vnd.api+json", "schema"]
                .map { |segment| segment.gsub("~", "~0").gsub("/", "~1").gsub(/[^\w.~-]/) { |c| format("%%%02X", c.ord) } }.join("/")
      expect(validator.ref("#/#{pointer}").valid?(body_of(response))).to be(true), "#{path}: #{response.body}"
    end
  end

  it "documents the default renderer's bodies the same way" do
    default = Class.new(ErrorsFixture::App[error_renderer: :default]).new.openapi
    stock = default.dig("paths", "/orders", "post", "responses", "409", "content", "application/json", "schema")
    expect(stock).to eq("$ref" => "#/components/schemas/Error_out_of_stock")
    expect(default.dig("components", "schemas", "Error_out_of_stock", "required")).to eq(%w[code message sku])
    expect(JSONSchemer.openapi(default).validate.to_a).to eq([])
  end
end
