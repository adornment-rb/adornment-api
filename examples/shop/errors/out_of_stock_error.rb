# frozen_string_literal: true

module Shop
  class OutOfStockError < Adornment::API::HTTPError
    status 409
    title "Out of stock"

    Field Integer
    attr_reader :item_id

    Field Integer
    attr_reader :available

    # `source:` names the input it is about: the line's quantity in the `order:` body (JSON:API
    # error documents show it as a pointer).
    from(OutOfStock) do |e|
      { item_id: e.item_id, available: e.available, detail: e.message, source: [:order, :lines, e.line, :quantity] }
    end
  end
end
