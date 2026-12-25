# frozen_string_literal: true

require "open3"
require "rbconfig"

# The package is self-contained: it loads from its own lib/ on adornment-core's public API, and
# loads Prism only when it reads signatures.
RSpec.describe "loading" do
  let(:core_lib) { File.join(Gem.loaded_specs.fetch("adornment-core").full_gem_path, "lib") }
  let(:model_lib) { File.join(Gem.loaded_specs.fetch("adornment-model").full_gem_path, "lib") }

  def ruby(code)
    rack = File.join(Gem.loaded_specs.fetch("rack").full_gem_path, "lib")
    # The bundle's json, not the older one that ships with Ruby (adornment-model needs >= 2.13)
    json = Gem.loaded_specs.fetch("json").full_require_paths.flat_map { |path| ["-I", path] }
    out, status = Open3.capture2e({ "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil }, RbConfig.ruby, "--disable-gems",
                                  "-I", LIB, "-I", core_lib, "-I", model_lib, "-I", rack, *json, "-e", code)
    [out, status.success?]
  end

  it "loads from this folder's lib/ with adornment-core and adornment-model, without Bundler, Prism or dry-rb" do
    out, ok = ruby(<<~RUBY)
      require "json"
      require "adornment/api"
      features = $LOADED_FEATURES
      puts JSON.generate(
        api: features.grep(%r{/adornment/api[./]}).all? { |f| f.start_with?(#{LIB.inspect}) },
        prism: features.any?(%r{/prism/}),
        dry: features.grep(%r{/dry/}).size
      )
    RUBY
    expect(ok).to be(true), out
    expect(JSON.parse(out.lines.last)).to eq("api" => true, "prism" => false, "dry" => 0)
  end

  it "builds and serves an app without loading Prism (parameters are metadata), and without Bundler" do
    out, ok = ruby(<<~RUBY)
      require "adornment/api"
      class PingOut
        include Adornment::Model[extra: :forbid]
        Field Boolean
        attr_reader :ok
      end
      class PingEndpoint
        include Adornment::API::Endpoint
        Get "/ping"
        Output PingOut
        def ping = { ok: true }
      end
      eval "class PingApp < Adornment::API::App; mount PingEndpoint; end" # rubocop:disable Security/Eval
      app = PingApp.new
      status, _, body = app.call("REQUEST_METHOD" => "GET", "PATH_INFO" => "/ping", "rack.input" => StringIO.new)
      puts [$LOADED_FEATURES.any?(%r{/prism/}) ? "prism" : "no prism", status, body.join].join(" ")
    RUBY
    expect(ok).to be(true), out
    expect(out.lines.last.strip).to eq('no prism 200 {"ok":true}')
  end

  it "decodes a query and a form with nothing else loaded: a server requires less than the specs do" do
    out, ok = ruby(<<~RUBY)
      require "adornment/api"
      class Said
        include Adornment::Model[]
        Field String
        attr_reader :text
      end
      class EchoEndpoint
        include Adornment::API::Endpoint
        Get "/echo"
        Output Said
        Params text: Query[String]
        def query(text:) = { text: text }
        Post "/echo"
        Output Said
        Params text: Form[String]
        def form(text:) = { text: text }
      end
      eval "class EchoApp < Adornment::API::App; mount EchoEndpoint; end" # rubocop:disable Security/Eval
      app = EchoApp.new
      env = { "PATH_INFO" => "/echo", "rack.errors" => $stderr }
      query = env.merge("REQUEST_METHOD" => "GET", "QUERY_STRING" => "text=a+%C3%A9", "rack.input" => StringIO.new)
      form = env.merge("REQUEST_METHOD" => "POST", "QUERY_STRING" => "", "CONTENT_TYPE" => "application/x-www-form-urlencoded",
                       "rack.input" => StringIO.new("text=a+%C3%A9".b))
      puts [query, form].map { |request| app.call(request).then { |status, _, body| [status, body.join].join(" ") } }
    RUBY
    expect(ok).to be(true), out
    expect(out.force_encoding("UTF-8").lines(chomp: true)).to eq(['200 {"text":"a é"}'] * 2)
  end

  # An error class compiled while the gem loads made later app models measurably slower
  # (GET /search of the benchmark app: -4% with YJIT, -3% without); error classes compile when an
  # app is built instead.
  it "compiles no model class while it loads" do
    out, ok = ruby('require "adornment/api"; puts Adornment::Model.classes.count(&:model_compiled?)')
    expect(ok).to be(true), out
    expect(out.lines.last.strip).to eq("0")
  end
end
