# frozen_string_literal: true

module Shop
  # One item of an order, as it was then: a later price change does not alter the order.
  OrderLine = Struct.new(:item_id, :name, :unit_price, :quantity, keyword_init: true)
end
