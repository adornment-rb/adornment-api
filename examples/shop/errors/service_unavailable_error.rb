# frozen_string_literal: true

module Shop
  class ServiceUnavailableError < Adornment::API::HTTPError[
    status: 503, headers: { "Retry-After" => Integer },
    description: "The shop is read-only, or a provider it asks fails: try again after `Retry-After` seconds"
  ]
  end
end
