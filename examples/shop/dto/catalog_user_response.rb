# frozen_string_literal: true

module Shop
  # A user as the catalogue shows one: an item's seller, a review's author. One type for both, so
  # a user who is both is included once.
  class CatalogUserResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "users"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end
end
