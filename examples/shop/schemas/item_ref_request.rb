# frozen_string_literal: true

module Shop
  # Another item a JSON:API request document links to (an accessory): only its id is read.
  class ItemRefRequest
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "items"]

    Field Integer
    attr_reader :id
  end
end
