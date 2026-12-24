# frozen_string_literal: true

require_relative "../../support/guide"

# Its `json` blocks are `security` of the app's first operation, or the entry of a security scheme.
RSpec.describe "docs/security.md" do
  include_examples "a guide that runs", "docs/security.md", at_least: 16

  def documented(app, name)
    return app.openapi.fetch("paths").values.first.values.first["security"] if name == "security"

    app.openapi.dig("components", "securitySchemes", name)
  end

  it "has an example of every scheme and names every option" do
    security = R::Security
    schemes = security.constants.map { |name| security.const_get(name) }.grep(Class).select { |klass| klass < security::Scheme } - [security::APIKey]
    code = blocks.filter_map { |language, block, _| block if language == "ruby" }.join
    made = schemes.map { |klass| klass.name.split("::").last }
    expect(made.reject { |name| code.include?("S::#{name}.new(") }).to eq([])
    options = schemes.flat_map { |klass| klass.instance_method(:initialize).parameters.map(&:last) }.uniq
    expect(options.reject { |name| text.include?("`#{name}:") || text.include?("(#{name}:") }).to eq([])
    flows = security::FLOWS.flat_map { |flow, (_, fields)| [flow, *fields] } + security::FLOW_FIELDS.keys
    expect(flows.uniq.reject { |name| text.include?("`#{name}:`") }).to eq([])
  end
end
