# frozen_string_literal: true

# Loaded by error_openapi_spec: error responses documented from Raises (an HTTPError with fields,
# an exception mapped with `from`, an ExceptionHandler with two return types at one status) under
# the :json_api renderer. Its mappings are global, so its exception classes are its own.
module ErrorsFixture
  module Orders
    class OutOfStock < StandardError
      def sku = "A-1"
    end
  end

  module Payments
    class Declined < StandardError
      attr_accessor :retryable
    end
  end

  class OrderIn
    include Adornment::Model[]

    Field Integer, ge: 1
    attr_reader :quantity
  end

  class OrderOut
    include Adornment::Model[]

    Field Integer
    attr_reader :id
  end

  class ItemNotFound < Adornment::API::HTTPError
    status 404
    title "Item not found"

    Field Integer
    attr_reader :item_id
  end

  class OutOfStock < Adornment::API::HTTPError
    status 409
    title "Out of stock"

    Field String
    attr_reader :sku

    from Orders::OutOfStock
  end

  class CardDeclined < Adornment::API::HTTPError
    status 402
    title "Card declined"
  end

  class PaymentUnavailable < Adornment::API::HTTPError
    status 402
    title "Payment unavailable"
    headers "Retry-After" => Integer
  end

  class Handlers
    include Adornment::API::ErrorHandlers

    ExceptionHandler Payments::Declined, [CardDeclined, PaymentUnavailable]
    def declined(exc) = exc.retryable ? PaymentUnavailable.new.with_headers("Retry-After" => 5) : CardDeclined.new
  end

  class OrdersEndpoint
    include Adornment::API::Endpoint

    Post "/orders"
    Output OrderOut, status: 201
    Raises [Orders::OutOfStock, Payments::Declined]
    Params order: Body[OrderIn], fail: Query[Optional[String], default: nil]
    def create(order:, fail:)
      raise Orders::OutOfStock if fail == "stock"

      declined = Payments::Declined.new.tap { |e| e.retryable = fail == "later" }
      raise declined if %w[card later].include?(fail)

      { id: order.quantity }
    end

    Get "/items/{id}"
    Output OrderOut
    Raises ItemNotFound
    Params id: Path[Integer]
    def show(id:) = id == 1 ? { id: 1 } : raise(ItemNotFound.new(item_id: id).at(:id))
  end

  class App < Adornment::API::App[info: { title: "Errors", version: "1" }, error_renderer: :json_api, error_handlers: [Handlers],
                                  strict: false]
    mount OrdersEndpoint
  end
end
