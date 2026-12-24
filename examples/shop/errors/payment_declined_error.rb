# frozen_string_literal: true

module Shop
  class PaymentDeclinedError < Adornment::API::HTTPError[
    status: 402, title: "Payment declined", description: "Nothing was charged: use another payment method"
  ]
  end
end
