# frozen_string_literal: true

Shop.require_siblings(__FILE__, "current_user")

module Shop
  # A signed-in user is required: 401 otherwise. Every operation that builds it documents the 401
  # and its security requirements.
  class RequireUser
    include Adornment::API::Deps[]

    # @return [User]
    attr_reader :user

    Raises UnauthorizedError
    Params current: Dep[CurrentUser]
    def initialize(current:)
      @user = current.user or raise UnauthorizedError.new.with_headers("WWW-Authenticate" => "Bearer")
    end
  end
end
