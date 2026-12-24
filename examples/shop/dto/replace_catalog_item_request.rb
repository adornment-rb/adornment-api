# frozen_string_literal: true

Shop.require_siblings(__FILE__, "catalog_item_request")

module Shop
  # PUT /catalog/items/{id}: the whole item, as CatalogItemRequest reads it, but JSON:API
  # requires the id in the document. A redeclared field replaces the inherited one in its place.
  # What the document leaves out takes its default (no stock, no tags, no category, ...).
  # A description is of one class: a subclass says its own.
  class ReplaceCatalogItemRequest < CatalogItemRequest
    include Adornment::Model[description: "The whole item: what is left out takes its default."]

    Field String, description: "The id the URL names", examples: ["1"]
    attr_reader :id
  end
end
