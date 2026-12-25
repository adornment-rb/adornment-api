# frozen_string_literal: true

module Shop
  # One line of an order: an unknown key in it is a 422 at that line.
  class OrderLineRequest
    include Adornment::Model[extra: :forbid, description: "An item, and how many of it."]

    Field Integer, ge: 1, examples: [1]
    attr_reader :item_id

    Field Integer, default: 1, ge: 1, le: 10
    attr_reader :quantity
  end
end
