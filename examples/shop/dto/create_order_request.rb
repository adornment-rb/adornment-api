# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_request", "order_line_request")

module Shop
  # POST /orders: nested models all the way down. A 422 locates each failure in them
  # (["body", "lines", 1, "quantity"], ["body", "shipping_address", "zip"]).
  class CreateOrderRequest
    include Adornment::Model[extra: :forbid, description: "What to buy, where to send it and how to pay."]

    Field List[OrderLineRequest], min_items: 1, max_items: 20
    attr_reader :lines

    Field AddressRequest, description: "Where the items are sent"
    attr_reader :shipping_address

    Field Optional[AddressRequest], default: nil, description: "The shipping address when it is left out or null"
    attr_reader :billing_address

    Field String, pattern: /\Apm_\w+\z/, examples: ["pm_card_visa"],
                  description: "The payment provider's id of a card. `pm_card_declined` is declined, " \
                               "`pm_card_processing_error` fails at the provider, any other is charged."
    attr_reader :payment_method_id
  end
end
