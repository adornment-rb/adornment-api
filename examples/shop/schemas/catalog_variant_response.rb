# frozen_string_literal: true

module Shop
  class CatalogVariantResponse
    include Adornment::Model[description: "A colour and size an item comes in."]
    include Adornment::API::JSONAPI::Resource[type: "variants"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :color

    Field Optional[String]
    attr_reader :size

    Field Integer, description: "How many are left"
    attr_reader :stock

    Field Float, description: "In USD: its own price, or the item's"
    attr_reader :price
  end
end
