# frozen_string_literal: true

module Shop
  class CatalogBrandResponse
    include Adornment::Model[description: "A maker of items."]
    include Adornment::API::JSONAPI::Resource[type: "brands"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String, description: "ISO 3166 country code", examples: ["DE"]
    attr_reader :country
  end
end
