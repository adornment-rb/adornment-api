# frozen_string_literal: true

Shop.require_siblings(__FILE__, "require_user")

module Shop
  # An admin is required: 401 when nobody is signed in (or a token without the admin scope), 403
  # for other users.
  class RequireAdmin
    include Adornment::API::Deps[]

    # @return [User]
    attr_reader :user

    Raises ForbiddenError
    Params current: Security[RequireUser, scopes: ["admin"]]
    def initialize(current:)
      raise ForbiddenError, "Admins only" unless current.user.admin?

      @user = current.user
    end
  end
end
