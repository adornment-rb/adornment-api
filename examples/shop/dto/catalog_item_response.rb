# frozen_string_literal: true

Shop.require_siblings(__FILE__, "catalog_category_response", "catalog_user_response", "catalog_review_response",
                      "catalog_brand_response", "catalog_variant_response", "dimensions_response", "catalog_item_meta_response")

module Shop
  class CatalogItemResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "items", meta: CatalogItemMetaResponse]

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

    Field Optional[String]
    attr_reader :description

    Field String
    attr_reader :condition

    Field Optional[String]
    attr_reader :sku

    Field Optional[DimensionsResponse]
    attr_reader :dimensions

    Field Optional[Date]
    attr_reader :available_from

    Field Optional[CatalogCategoryResponse] # to-one, may be empty
    attr_reader :category

    Field Optional[CatalogBrandResponse] # to-one, may be empty
    attr_reader :brand

    Field CatalogUserResponse # to-one
    attr_reader :seller

    # To-many, to the same type. nil: not loaded (an accessory's own accessories), so no linkage.
    Field Optional[List[CatalogItemResponse]], default: nil
    attr_reader :accessories

    Field List[CatalogVariantResponse] # to-many
    attr_reader :variants

    # To-many. nil: not loaded, so the document has no relationship object for it (the item's meta
    # has the review count and average either way).
    Field Optional[List[CatalogReviewResponse]], default: nil
    attr_reader :reviews
  end
end
