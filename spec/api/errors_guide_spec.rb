# frozen_string_literal: true

require_relative "../support/guide"

# Its `json` blocks are responses (`POST /items 409`) and components (`Error_name_taken`).
RSpec.describe "docs/errors.md" do
  include_examples "a guide that runs", "docs/errors.md", at_least: 3

  def documented(app, name)
    verb, path, status = name.split
    return app.openapi.dig("components", "schemas", name) unless status

    app.openapi.dig("paths", path, verb.downcase, "responses", status)
  end

  it "names every setting, every built-in error, every name a field cannot have and every method of a format" do
    settings = R::ErrorSettings::RULES.keys.map { |key| "| `#{key}:` |" }
    built_in = R::Runtime::BUILTIN_ERRORS.map { |klass| "| #{klass.status} | `#{klass.name.delete_prefix('Adornment::API::')}` |" }
    taken = (R::ErrorSettings::RESERVED + R::Runtime::Renderers::INTERFACE).map { |name| "`#{name}" }
    methods = %w[body schema content_type envelope needs_context? fallback_body].map { |name| "| `#{name}" }
    expect((settings + built_in + taken + methods).reject { |said| text.include?(said) }).to eq([])
  end

  describe "with its classes" do
    before { blocks.each { |language, code, line| app_of(code, line) if language == "ruby" } }

    it "says the message of each way to raise" do
      rows = text.scan(/^\| `(raise [^`]+)` \| "([^"]+)"/)
      said = rows.map do |code, _|
        guide.module_eval(code)
      rescue R::HTTPError => e
        e.detail
      end
      expect(said).to eq(rows.map(&:last))
      expect(rows.size).to eq(3)
    end

    it "shows formats whose answers fit their schemas" do
      problems = [["ShelvesApp", "/shelves"], ["BinsApp", "/bins"], ["CatalogApp", "/catalog"]].flat_map do |name, path|
        app = guide.const_get(name).new
        document = JSONSchemer.openapi(app.openapi)
        ['{"name":"lamp"}', '{"name":""}', "{}", "{"].flat_map do |body|
          response = Rack::MockRequest.new(app).post(path, input: body, "CONTENT_TYPE" => "application/json")
          media = response.content_type.sub("/", "~1").sub("+", "%2B")
          schema = document.ref("#/paths/~1#{path.delete('/')}/post/responses/#{response.status}/content/#{media}/schema")
          schema.validate(JSON.parse(response.body)).map { |error| [name, body, error["error"]] }
        end
      end
      expect(problems).to eq([])
    end
  end
end
