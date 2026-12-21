# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module AliasSpec
  include Adornment::API::Parameters

  # An alias is its own action: its own route annotations and Params (nothing is copied), the
  # original's body and signature.
  RSpec.describe "aliased actions" do
    let(:out) { Models.build(v: ANY) }

    def users_endpoint
      out = self.out
      endpoint("UsersApi") do
        Get "/users/{id}"
        Output out
        Params id: Path[Integer], verbose: Query[R::Boolean, default: false]
        def show(id:, verbose:) = { v: [id, verbose] }

        Get "/profile/{id}"
        Output out
        Params id: Path[Integer], verbose: Query[R::Boolean, default: false]
        alias_method :profile, :show

        alias helper show # unannotated: a plain Ruby method, not a route
      end
    end

    it "serves the alias's own route with the original's body and its own Params" do
      app = build(users_endpoint)
      expect(body_of(request(app, :get, "/users/7"))).to eq("v" => [7, false])
      expect(body_of(request(app, :get, "/profile/8?verbose=true"))).to eq("v" => [8, true])
      expect(request(app, :get, "/profile/x").status).to eq(422)
    end

    it "documents both operations, with the same parameters" do
      paths = build(users_endpoint).openapi["paths"]
      expect(paths.keys).to contain_exactly("/users/{id}", "/profile/{id}")
      show, profile = paths.values_at("/users/{id}", "/profile/{id}").map { |item| item["get"] }
      expect(profile["operationId"]).not_to eq(show["operationId"])
      expect(profile["parameters"]).to eq(show["parameters"])
    end
  end
end
