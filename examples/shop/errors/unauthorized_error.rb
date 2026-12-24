# frozen_string_literal: true

module Shop
  class UnauthorizedError < Adornment::API::HTTPError[
    status: 401, headers: { "WWW-Authenticate" => String }, description: "Not signed in, or the token lacks a scope"
  ]
  end
end
