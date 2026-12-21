# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  class NotCancellable < DomainError
    attr_reader :order_status

    def initialize(order_status)
      @order_status = order_status
      super("A #{order_status} order cannot be cancelled")
    end
  end
end
