# frozen_string_literal: true

module Shop
  class CatalogBrandResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "brands"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String
    attr_reader :country
  end
end
