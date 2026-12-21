# frozen_string_literal: true

module Shop
  # Read-only mode, or the payment provider failing on its side: try again after Retry-After seconds.
  class ServiceUnavailableError < Adornment::API::HTTPError
    status 503
    headers "Retry-After" => Integer
  end
end
