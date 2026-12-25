# frozen_string_literal: true

Shop.require_siblings(__FILE__, "catalog_user_response")

module Shop
  class CatalogReviewResponse
    include Adornment::Model[description: "A user's review of an item."]
    include Adornment::API::JSONAPI::Resource[type: "reviews"]

    Field Integer
    attr_reader :id

    Field Integer, description: "1 to 5"
    attr_reader :rating

    Field String
    attr_reader :text

    Field Time
    attr_reader :created_at

    Field CatalogUserResponse # to-one: include=reviews.author
    attr_reader :author
  end
end
