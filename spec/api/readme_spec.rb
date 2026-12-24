# frozen_string_literal: true

require "open3"
require "rbconfig"
require "tmpdir"

# The README's examples run as shown, and answer what the README says they answer.
RSpec.describe "README" do
  let(:root) { File.expand_path("../..", __dir__) }
  let(:readme) { File.read(File.join(root, "README.md"), encoding: "UTF-8") }
  let(:quickstart) { readme[/## Quickstart\n\n```ruby\n(.*?)\n# config\.ru/m, 1] }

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

  # The error requests of the quickstart, sent to the app with the README's error format.
  let(:error_driver) do
    <<~'RUBY'
      require "rack/mock"

      app = ApiApp.new
      [["GET", "/items/abc", nil], ["GET", "/items/9", nil], ["POST", "/items", "{}"]].each do |method, path, json|
        env = json ? { input: json, "CONTENT_TYPE" => "application/json" } : {}
        response = Rack::MockRequest.new(app).request(method, path, env)
        puts "#{method} #{path} #{json} => #{response.status} #{response.body}".squeeze(" ")
      end
      puts "components: #{app.openapi['components']['schemas'].keys.grep(/\AError_/).join(', ')}"
    RUBY
  end

  # What a script prints, run in a process of its own on this folder's lib/.
  def output_of(script)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "readme.rb")
      File.write(path, script)
      output, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(root, "lib"), path, chdir: root)
      expect(status).to be_success, output
      output
    end
  end

  it "runs the quickstart app and answers as the README shows" do
    expect(quickstart).not_to be_nil
    expect(output_of("#{quickstart}\n#{driver}")).to eq(readme[/it answers:\n\n```text\n(.*?)```/m, 1])
  end

  it "runs the error format on the quickstart app and answers as the README shows" do
    format = readme[/\*\*Your own format\*\*.*?```ruby\n(.*?)```/m, 1]
    expect([quickstart, format]).to all(be_a(String))
    expect(output_of("#{quickstart}\n#{format}\n#{error_driver}")).to eq(readme[/the quickstart answers:\n\n```text\n(.*?)```/m, 1])
  end
end
