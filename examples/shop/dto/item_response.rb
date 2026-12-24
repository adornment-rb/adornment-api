# frozen_string_literal: true

Shop.require_siblings(__FILE__, "image_response")

module Shop
  # Built from an Item record: only these readers are read.
  class ItemResponse
    include Adornment::Model[description: "An item on sale."]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field Float, description: "In USD; in a search, in the currency its `meta` names"
    attr_reader :price

    Field Integer, description: "How many are left"
    attr_reader :stock

    Field List[String]
    attr_reader :tags

    Field Optional[Integer], description: "The category it is listed in"
    attr_reader :category_id

    Field Integer, description: "The user who sells it"
    attr_reader :owner_id

    Field Optional[ImageResponse], description: "null until one is uploaded"
    attr_reader :image

    Field Time
    attr_reader :created_at
  end
end
