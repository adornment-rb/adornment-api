# frozen_string_literal: true

Shop.require_siblings(__FILE__, "image_response")

module Shop
  # Built from an Item record: only these readers are read.
  class ItemResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field Float
    attr_reader :price

    Field Integer
    attr_reader :stock

    Field List[String]
    attr_reader :tags

    Field Optional[Integer]
    attr_reader :category_id

    Field Integer
    attr_reader :owner_id

    Field Optional[ImageResponse]
    attr_reader :image

    Field Time
    attr_reader :created_at
  end
end
