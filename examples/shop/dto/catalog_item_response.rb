# frozen_string_literal: true

Shop.require_siblings(__FILE__, "catalog_category_response", "catalog_user_response", "catalog_review_response",
                      "catalog_brand_response", "catalog_variant_response", "dimensions_response", "catalog_item_meta_response")

module Shop
  class CatalogItemResponse
    include Adornment::Model[description: "An item on sale."]
    include Adornment::API::JSONAPI::Resource[type: "items", meta: CatalogItemMetaResponse]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field Float, description: "In USD"
    attr_reader :price

    Field Integer, description: "How many are left"
    attr_reader :stock

    Field List[String]
    attr_reader :tags

    Field Optional[String]
    attr_reader :description

    Field String
    attr_reader :condition

    Field Optional[String], description: "The seller's own stock-keeping unit", examples: ["LMN-DESK-1"]
    attr_reader :sku

    Field Optional[DimensionsResponse], description: "The item's package"
    attr_reader :dimensions

    Field Optional[Date], description: "For preorders: the first day the item ships"
    attr_reader :available_from

    # To-one, may be empty
    Field Optional[CatalogCategoryResponse], description: "The category it is listed in"
    attr_reader :category

    # To-one, may be empty
    Field Optional[CatalogBrandResponse], description: "Its maker"
    attr_reader :brand

    Field CatalogUserResponse # to-one
    attr_reader :seller

    # To-many, to the same type. nil: not loaded (an accessory's own accessories), so no linkage.
    Field Optional[List[CatalogItemResponse]], default: nil, description: "Other items sold with this one; not given for an accessory"
    attr_reader :accessories

    # To-many
    Field List[CatalogVariantResponse], description: "The colours and sizes it comes in"
    attr_reader :variants

    # To-many. nil: not loaded, so the document has no relationship object for it (the item's meta
    # has the review count and average either way).
    Field Optional[List[CatalogReviewResponse]], default: nil,
                                                 description: "Newest first; not given for an accessory, nor in a list unless included"
    attr_reader :reviews
  end
end
