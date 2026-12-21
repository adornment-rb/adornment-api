# frozen_string_literal: true

module Shop
  # A bearer token: whose, and the scopes it grants.
  Token = Data.define(:user_id, :scopes)
end
