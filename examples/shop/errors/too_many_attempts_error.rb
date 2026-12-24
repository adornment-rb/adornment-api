# frozen_string_literal: true

module Shop
  class TooManyAttemptsError < Adornment::API::HTTPError[
    status: 429, headers: { "Retry-After" => Integer },
    description: "Too many failed sign-ins: try again after `Retry-After` seconds"
  ]
  end
end
