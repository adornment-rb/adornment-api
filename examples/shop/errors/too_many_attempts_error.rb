# frozen_string_literal: true

module Shop
  class TooManyAttemptsError < Adornment::API::HTTPError
    status 429
    headers "Retry-After" => Integer
  end
end
