# frozen_string_literal: true

# Authorization is not part of the gem: ActionPolicy returns as a plugin, and the core keeps no
# reference to it. The remaining names (the Authorization header, HTTPAuthorizationCredentials,
# OAuth2AuthorizationCodeBearer) are authentication and stay.
RSpec.describe "the gem without authorization" do
  PATTERN = /action_policy|ActionPolicy|Authorize\b|authorize[!?]|Public\(/

  it "has no authorization code in lib/ or sig/" do
    root = File.expand_path("../..", __dir__)
    files = Dir[File.join(root, "{lib,sig}", "**", "*.{rb,rbs}")]
    expect(files.size).to be > 20
    found = files.flat_map do |file|
      File.readlines(file, encoding: "UTF-8").each_with_index.filter_map do |line, i|
        "#{file.delete_prefix("#{root}/")}:#{i + 1}: #{line.strip}" if line.match?(PATTERN)
      end
    end
    expect(found).to eq([])
  end

  it "defines no authorization constants or hooks" do
    expect(%i[Authorization Authorize Public AuthorizationNotPerformed].select { |name| R.const_defined?(name, false) }).to eq([])
    expect(%i[register_guard guards].select { |name| R.respond_to?(name) }).to eq([])
    expect { require "adornment/api/authorization" }.to raise_error(LoadError)
  end
end
