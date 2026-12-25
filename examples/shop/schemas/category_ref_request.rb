# frozen_string_literal: true

module Shop
  # A category a JSON:API request document links to: only its id is read.
  class CategoryRefRequest
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "categories"]

    Field Integer
    attr_reader :id
  end
end
