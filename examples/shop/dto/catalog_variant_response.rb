# frozen_string_literal: true

module Shop
  class CatalogVariantResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "variants"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :color

    Field Optional[String]
    attr_reader :size

    Field Integer
    attr_reader :stock

    Field Float # its own price, else the item's
    attr_reader :price
  end
end
