# frozen_string_literal: true

Shop.require_siblings(__FILE__, "item_response", "page_meta_response")

module Shop
  # GET /items
  class ItemPageResponse
    include Adornment::Model[description: "A page of the items that match a search."]

    Field List[ItemResponse]
    attr_reader :items

    Field PageMetaResponse
    attr_reader :meta
  end
end
