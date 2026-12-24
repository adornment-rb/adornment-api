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
    include Adornment::Model[description: "An item to sell."]
    include Adornment::API::JSONAPI::Resource[type: "items"]

    CONDITIONS = %w[new used refurbished].freeze

    # Client-generated ids are not accepted; the field only lets the document carry one.
    Field Optional[String], default: nil, description: "Not used: the shop gives the item its id"
    attr_reader :id

    Field String, min_length: 1, max_length: 120, description: "Unique in the catalogue, in any case", examples: ["Floor lamp"]
    attr_reader :name

    Field Float, gt: 0, description: "In USD", examples: [59.9]
    attr_reader :price

    Field Integer, default: 0, ge: 0, description: "How many there are to sell", examples: [5]
    attr_reader :stock

    Field List[String, max_length: 30], default: [], max_items: 10, examples: [%w[lamp led]]
    attr_reader :tags

    Field Optional[String], default: nil, max_length: 2000, examples: ["A dimmable LED lamp."]
    attr_reader :description

    Field String, default: "new", in: CONDITIONS
    attr_reader :condition

    Field Optional[String], default: nil, pattern: /\A[A-Z0-9][A-Z0-9-]{2,31}\z/,
                            description: "The seller's own stock-keeping unit, unique in the catalogue", examples: ["LMN-FLOOR-1"]
    attr_reader :sku

    # An attribute holding an object
    Field Optional[DimensionsRequest], default: nil, description: "The item's package"
    attr_reader :dimensions

    Field Optional[Date], default: nil, description: "For preorders: the first day the item ships", examples: ["2027-03-01"]
    attr_reader :available_from

    # To-one: data.relationships.category
    Field Optional[CategoryRefRequest], default: nil, description: "The category it is listed in"
    attr_reader :category

    # To-one: data.relationships.brand
    Field Optional[BrandRefRequest], default: nil, description: "Its maker"
    attr_reader :brand

    # To-many
    Field List[ItemRefRequest], default: [], max_items: 10, description: "Other items sold with this one"
    attr_reader :accessories

    # To-many, new: each one in `included`
    Field List[VariantRequest], default: [], max_items: 20, description: "The colours and sizes it comes in, created with it"
    attr_reader :variants
  end
end
