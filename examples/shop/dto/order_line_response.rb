# frozen_string_literal: true

module Shop
  class OrderLineResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :item_id

    Field String
    attr_reader :name

    Field Float
    attr_reader :unit_price

    Field Integer
    attr_reader :quantity
  end
end
