# frozen_string_literal: true

module Shop
  class InvalidCredentialsError < Adornment::API::HTTPError
    status 401
  end
end
