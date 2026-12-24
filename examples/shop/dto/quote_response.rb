# frozen_string_literal: true

Shop.require_siblings(__FILE__, "order_line_response")

module Shop
  class QuoteResponse
    include Adornment::Model[description: "What an order would cost now."]

    Field List[OrderLineResponse]
    attr_reader :lines

    Field Float, description: "In USD"
    attr_reader :total
  end
end
