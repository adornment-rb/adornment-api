# frozen_string_literal: true

module Shop
  # The meta of a page of the catalogue (`page[number]`, `page[size]`).
  class CatalogPageMetaResponse
    include Adornment::Model[description: "Where the page is in the catalogue."]

    Field Integer
    attr_reader :page

    Field Integer, description: "The most items a page has"
    attr_reader :per_page

    Field Integer, description: "Items on every page"
    attr_reader :total

    Field Integer, description: "How many pages there are"
    attr_reader :pages
  end
end
