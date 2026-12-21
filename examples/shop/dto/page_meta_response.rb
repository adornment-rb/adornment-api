# frozen_string_literal: true

module Shop
  class PageMetaResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :page

    Field Integer
    attr_reader :per_page

    # Items matching the filters, on every page
    Field Integer
    attr_reader :total

    # The currency of the prices (the `currency` cookie)
    Field String
    attr_reader :currency
  end
end
