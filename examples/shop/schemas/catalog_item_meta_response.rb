# frozen_string_literal: true

module Shop
  # The meta of every catalogue item, in every document (as an accessory too).
  class CatalogItemMetaResponse
    include Adornment::Model[description: "The item's review summary, whether or not its reviews are included."]

    Field Integer
    attr_reader :review_count

    Field Optional[Float], description: "1 to 5; null without a review", examples: [4.5]
    attr_reader :average_rating
  end
end
