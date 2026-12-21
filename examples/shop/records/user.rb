# frozen_string_literal: true

module Shop
  # `api_key`: for scripts (the X-API-Key header); `addresses`: name => Address ("home", "office").
  User = Struct.new(:id, :email, :name, :password_digest, :role, :api_key, :addresses, keyword_init: true) do
    def admin? = role == "admin"

    # The OAuth2 scopes the user may be given.
    def scopes = admin? ? %w[items orders admin] : %w[items orders]

    # Admins may change every item; others only their own.
    def may_edit?(item) = admin? || item.owner_id == id
  end
end
