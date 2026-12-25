# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_response", "order_line_response")

module Shop
  class OrderResponse
    include Adornment::Model[description: "An order."]

    Field Integer
    attr_reader :id

    Field String, in: %w[paid shipped cancelled], description: "Only a `paid` order can be cancelled"
    attr_reader :status

    Field List[OrderLineResponse]
    attr_reader :lines

    Field Float, description: "In USD"
    attr_reader :total

    Field AddressResponse
    attr_reader :shipping_address

    Field AddressResponse
    attr_reader :billing_address

    Field Time
    attr_reader :created_at
  end
end
