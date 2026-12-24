# frozen_string_literal: true

module Shop
  class NotCancellableError < Adornment::API::HTTPError[status: 409, title: "Not cancellable", description: "Only a paid order can be cancelled"]
    Field String
    attr_reader :order_status

    # No block: built from the exception's readers (NotCancellableError.new(order_status: e.order_status)).
    from NotCancellable

    def detail = "A #{order_status} order cannot be cancelled"
  end
end
