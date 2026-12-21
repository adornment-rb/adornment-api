# frozen_string_literal: true

module Shop
  # The meta of a page of the catalogue (`page[number]`, `page[size]`).
  class CatalogPageMetaResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :page

    Field Integer
    attr_reader :per_page

    # Items on every page
    Field Integer
    attr_reader :total

    Field Integer
    attr_reader :pages
  end
end
