# frozen_string_literal: true

Shop.require_siblings(__FILE__, "category_ref_request", "brand_ref_request", "item_ref_request", "variant_request", "dimensions_request")

module Shop
  # POST /catalog/items: a JSON:API request document, read into this resource. Fields whose type
  # is a resource are relationships, read from data.relationships; the others are attributes.
  # The category, brand and accessories exist already: the document links them by type and id.
  # The variants are created with the item: each is linked and sent whole in `included`. Errors
  # name the place in the document (["body", "data", "attributes", "price"],
  # ["body", "included", 0, "attributes", "size"]).
  class CatalogItemRequest
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "items"]

    CONDITIONS = %w[new used refurbished].freeze

    # Client-generated ids are not accepted; the field only lets the document carry one.
    Field Optional[String], default: nil
    attr_reader :id

    Field String, min_length: 1, max_length: 120
    attr_reader :name

    Field Float, gt: 0
    attr_reader :price

    Field Integer, default: 0, ge: 0
    attr_reader :stock

    Field List[String, max_length: 30], default: [], max_items: 10
    attr_reader :tags

    Field Optional[String], default: nil, max_length: 2000
    attr_reader :description

    Field String, default: "new", in: CONDITIONS
    attr_reader :condition

    # The seller's own stock-keeping unit: unique in the catalogue.
    Field Optional[String], default: nil, pattern: /\A[A-Z0-9][A-Z0-9-]{2,31}\z/
    attr_reader :sku

    Field Optional[DimensionsRequest], default: nil # an attribute holding an object
    attr_reader :dimensions

    # For preorders: the first day the item ships.
    Field Optional[Date], default: nil
    attr_reader :available_from

    Field Optional[CategoryRefRequest], default: nil # to-one: data.relationships.category
    attr_reader :category

    Field Optional[BrandRefRequest], default: nil # to-one: data.relationships.brand
    attr_reader :brand

    Field List[ItemRefRequest], default: [], max_items: 10 # to-many: other items sold with this one
    attr_reader :accessories

    Field List[VariantRequest], default: [], max_items: 20 # to-many, new: each one in `included`
    attr_reader :variants
  end
end
