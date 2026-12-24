# frozen_string_literal: true

# Shared by the security specs: schemes, Security[...], SecurityScopes, dependencies=, the
# token request forms and the OpenAPI they produce.
S = R::Security unless defined?(S)

RSpec.shared_context "security" do
  let(:out) { Models.build(v: ANY) }

  def auth(value) = { "HTTP_AUTHORIZATION" => value }
  def basic(text) = "Basic #{[text].pack('m0')}"

  # `scheme.call` on a request built from `env`: the value, or [:error, challenge] for a 401.
  def extract(scheme, env = {}, path: "/")
    scheme.call(Rack::Request.new(Rack::MockRequest.env_for(path, env)))
  rescue S::NotAuthenticated => e
    [:error, e.challenge]
  end
end
