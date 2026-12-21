# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_request", "order_line_request")

module Shop
  # POST /orders: nested models all the way down. A 422 locates each failure in them
  # (["body", "lines", 1, "quantity"], ["body", "shipping_address", "zip"]).
  class CreateOrderRequest
    include Adornment::Model[extra: :forbid]

    Field List[OrderLineRequest], min_items: 1, max_items: 20
    attr_reader :lines

    Field AddressRequest
    attr_reader :shipping_address

    # Absent or null: the shipping address
    Field Optional[AddressRequest], default: nil
    attr_reader :billing_address

    # A payment method from the payment provider (pm_card_declined is declined,
    # pm_card_processing_error fails on its side)
    Field String, pattern: /\Apm_\w+\z/
    attr_reader :payment_method_id
  end
end
