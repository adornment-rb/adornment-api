# frozen_string_literal: true

module Shop
  # A brand a JSON:API request document links to: only its id is read.
  class BrandRefRequest
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "brands"]

    Field Integer
    attr_reader :id
  end
end
