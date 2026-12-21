# frozen_string_literal: true

require "open3"
require "rbconfig"

# examples/shop has its own suite (examples/shop/spec: a file per endpoint, and a run fails if an
# operation has no spec). It runs here on this package's bundle, so every leg of the matrix
# (Rack 2 and 3, with and without YJIT) runs it too.
RSpec.describe "the shop example's own suite" do
  it "passes, with a spec for every operation" do
    root = File.expand_path("../..", __dir__)
    gemfile = defined?(Bundler) ? Bundler.default_gemfile.to_s : File.join(root, "Gemfile")
    out, status = Open3.capture2e({ "BUNDLE_GEMFILE" => gemfile }, RbConfig.ruby, "-S", "bundle", "exec", "rspec",
                                  chdir: File.join(root, "examples/shop"))
    expect(status).to be_success, out
    expect(out).to match(/^\d+ examples, 0 failures$/)
  end
end
