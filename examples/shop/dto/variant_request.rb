# frozen_string_literal: true

module Shop
  # A variant created with its item: a JSON:API request document links it from
  # data.relationships.variants and sends it whole in `included`, under an id of the client's
  # choosing ("red-m"), which only pairs the link with the resource. The shop gives it its own id.
  class VariantRequest
    include Adornment::Model[extra: :forbid]
    include Adornment::API::JSONAPI::Resource[type: "variants"]

    SIZES = %w[XS S M L XL].freeze

    Field String, min_length: 1, max_length: 40
    attr_reader :id

    Field String, min_length: 1, max_length: 30
    attr_reader :color

    Field Optional[String], default: nil, in: SIZES
    attr_reader :size

    Field Integer, default: 0, ge: 0
    attr_reader :stock

    Field Optional[Float], default: nil, gt: 0 # nil: the item's price
    attr_reader :price
  end
end
