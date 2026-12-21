# frozen_string_literal: true

module Shop
  # `condition`: "new", "used" or "refurbished". `accessory_ids`: other items sold with this one.
  Item = Struct.new(:id, :name, :price, :stock, :tags, :category_id, :owner_id, :image, :created_at, :description, :condition, :sku,
                    :dimensions, :available_from, :brand_id, :accessory_ids, keyword_init: true)
end
