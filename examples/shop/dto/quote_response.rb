# frozen_string_literal: true

Shop.require_siblings(__FILE__, "order_line_response")

module Shop
  # What an order would cost now: nothing is charged or reserved.
  class QuoteResponse
    include Adornment::Model[]

    Field List[OrderLineResponse]
    attr_reader :lines

    Field Float
    attr_reader :total
  end
end
