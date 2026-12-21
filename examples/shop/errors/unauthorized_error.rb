# frozen_string_literal: true

module Shop
  # No user signed in: neither a session nor a valid bearer token.
  class UnauthorizedError < Adornment::API::HTTPError
    status 401
    headers "WWW-Authenticate" => String
  end
end
