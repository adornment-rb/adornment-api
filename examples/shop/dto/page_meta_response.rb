# frozen_string_literal: true

module Shop
  class PageMetaResponse
    include Adornment::Model[description: "Where the page is in what was found."]

    Field Integer
    attr_reader :page

    Field Integer, description: "The most items a page has"
    attr_reader :per_page

    Field Integer, description: "Items matching the filters, on every page"
    attr_reader :total

    Field String, description: "The currency of the prices", examples: ["USD"]
    attr_reader :currency
  end
end
