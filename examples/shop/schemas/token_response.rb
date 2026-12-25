# frozen_string_literal: true

module Shop
  # POST /auth/token: OAuth2's token response.
  class TokenResponse
    include Adornment::Model[description: "An OAuth2 access token."]

    Field String, description: "Send it as `Authorization: Bearer <token>`"
    attr_reader :access_token

    Field String, default: "bearer"
    attr_reader :token_type

    Field String, description: "The scopes granted, separated by spaces", examples: ["items orders"]
    attr_reader :scope
  end
end
