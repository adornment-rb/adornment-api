# frozen_string_literal: true

Shop.require_siblings(__FILE__, "catalog_item_request")

module Shop
  # PUT /catalog/items/{id}: the whole item, as CatalogItemRequest reads it, but JSON:API
  # requires the id in the document. A redeclared field replaces the inherited one in its place.
  # What the document leaves out takes its default (no stock, no tags, no category, ...).
  class ReplaceCatalogItemRequest < CatalogItemRequest
    Field String
    attr_reader :id
  end
end
