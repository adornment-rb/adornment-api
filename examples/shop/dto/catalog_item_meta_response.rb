# frozen_string_literal: true

module Shop
  # The meta of every catalogue item, in every document (as an accessory too): its review
  # summary, whether or not the reviews are included.
  class CatalogItemMetaResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :review_count

    Field Optional[Float] # nil: no review yet
    attr_reader :average_rating
  end
end
