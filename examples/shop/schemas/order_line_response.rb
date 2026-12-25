# frozen_string_literal: true

module Shop
  class OrderLineResponse
    include Adornment::Model[description: "An item, with its price at the time."]

    Field Integer
    attr_reader :item_id

    Field String
    attr_reader :name

    Field Float, description: "In USD"
    attr_reader :unit_price

    Field Integer
    attr_reader :quantity
  end
end
