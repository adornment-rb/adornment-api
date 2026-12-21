# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

# The README's quickstart runs as shown, and answers what the README says it answers.
RSpec.describe "README" do
  let(:root) { File.expand_path("../..", __dir__) }
  let(:readme) { File.read(File.join(root, "README.md"), encoding: "UTF-8") }

  # The requests the README's output shows, sent through Rack::MockRequest.
  let(:driver) do
    <<~'RUBY'
      require "rack/mock"

      app = ItemsApp.new
      [["GET", "/items/1", nil], ["GET", "/items/abc", nil], ["GET", "/items/9", nil],
       ["POST", "/items", '{"name":"Desk"}'], ["POST", "/items", "{}"]].each do |method, path, json|
        env = json ? { input: json, "CONTENT_TYPE" => "application/json" } : {}
        response = Rack::MockRequest.new(app).request(method, path, env)
        puts "#{method} #{path} #{json} => #{response.status} #{response.headers['location']} #{response.body}".squeeze(" ")
      end
      puts "operations: #{app.operations.map(&:operation_id).join(', ')}"
      puts "OpenAPI paths: #{app.openapi['paths'].keys.join(', ')}"
    RUBY
  end

  it "runs the quickstart app and answers as the README shows" do
    app = readme[/## Quickstart\n\n```ruby\n(.*?)\n# config\.ru/m, 1]
    expect(app).not_to be_nil
    out = Dir.mktmpdir do |dir|
      script = File.join(dir, "quickstart.rb")
      File.write(script, "#{app}\n#{driver}")
      output, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(root, "lib"), script, chdir: root)
      expect(status).to be_success, output
      output
    end
    expect(out).to eq(readme[/it answers:\n\n```text\n(.*?)```/m, 1])
  end
end
