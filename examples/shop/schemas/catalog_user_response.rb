# frozen_string_literal: true

module Shop
  # One type for sellers and authors, so a user who is both is included once.
  class CatalogUserResponse
    include Adornment::Model[description: "A user as the catalogue shows one: an item's seller or a review's author."]
    include Adornment::API::JSONAPI::Resource[type: "users"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end
end
