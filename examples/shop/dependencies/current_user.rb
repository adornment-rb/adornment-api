# frozen_string_literal: true

Shop.require_siblings(__FILE__, "schemes")

module Shop
  # The caller, from a bearer token, an API key or the session; nil for anonymous visitors. Its
  # constructor declares what it needs, like an action.
  #
  # A token must grant every scope required on the way here: `Security[RequireUser, scopes: ["orders"]]`
  # in an action reaches this constructor as `security_scopes`. Sessions and API keys are the
  # user's own and carry all their scopes.
  class CurrentUser
    include Adornment::API::Deps[]

    # @return [User, nil]
    attr_reader :user

    Raises UnauthorizedError
    Params request: Request, users: Dep[UserRepository], security_scopes: SecurityScopes,
           _session: Security[Schemes::SESSION], token: Security[Schemes::BEARER], api_key: Security[Schemes::API_KEY]
    def initialize(request:, users:, security_scopes:, _session:, token:, api_key:)
      @user =
        if token then from_token(users, token, security_scopes)
        elsif api_key then users.find_by_api_key(api_key)
        else users.find(request.session["user_id"])
        end
    end

    private

    def from_token(users, token, security_scopes)
      grant = users.token(token) or return nil
      missing = security_scopes.scopes - grant.scopes
      return users.find(grant.user_id) if missing.empty?

      raise UnauthorizedError.new.with_detail("The token does not grant: #{missing.join(' ')}")
                             .with_headers("WWW-Authenticate" => %(Bearer scope="#{security_scopes.scope_str}"))
    end
  end
end
