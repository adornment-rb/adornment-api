# frozen_string_literal: true

module Shop
  class InvalidCredentialsError < Adornment::API::HTTPError[status: 401, description: "The email address or the password is wrong"]; end
end
