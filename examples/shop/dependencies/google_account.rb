# frozen_string_literal: true

Shop.require_siblings(__FILE__, "schemes")

module Shop
  # The Google account of a token from Google's sign-in (Schemes::GOOGLE). The scheme only reads
  # the token; this class asks Google whose it is.
  class GoogleAccount
    include Adornment::API::Deps[]

    RETRY_AFTER = 30

    # @return [String] the account's email address, verified by Google
    attr_reader :email

    Raises [UnauthorizedError, ServiceUnavailableError]
    Params token: Security[Schemes::GOOGLE], security_scopes: SecurityScopes, tokens: Dep[GoogleTokens]
    def initialize(token:, security_scopes:, tokens:)
      # Without a client of its own the shop accepts no Google token, and asks Google nothing.
      info = GOOGLE_CLIENT_ID && tokens.info(token)
      # `aud` is the client the token was issued to. A token Google issued to another app is
      # valid at Google and must not sign anyone in here.
      refuse("Not a Google token for this shop") unless info && info["aud"] == GOOGLE_CLIENT_ID
      # Every scope required on the way here: `Security[GoogleAccount, scopes: [...]]`.
      missing = security_scopes.scopes - info["scope"].to_s.split
      refuse("The token does not grant: #{missing.join(' ')}") unless missing.empty?
      # tokeninfo answers "true" as text.
      refuse("Google has not verified this email address") unless info["email"] && info["email_verified"].to_s == "true"

      @email = info["email"]
    rescue GoogleUnavailable
      raise ServiceUnavailableError.new.with_detail("Google could not be reached").with_headers("Retry-After" => RETRY_AFTER)
    end

    private

    def refuse(detail) = raise(UnauthorizedError.new.with_detail(detail).with_headers("WWW-Authenticate" => "Bearer"))
  end
end
