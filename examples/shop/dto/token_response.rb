# frozen_string_literal: true

module Shop
  # POST /auth/token: OAuth2's token response.
  class TokenResponse
    include Adornment::Model[]

    Field String
    attr_reader :access_token

    Field String, default: "bearer"
    attr_reader :token_type

    # The scopes granted, space-separated
    Field String
    attr_reader :scope
  end
end
