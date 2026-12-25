# frozen_string_literal: true

module Shop
  # Buying. A quote is public; orders need a signed-in user (a token needs the "orders" scope), who
  # only sees their own.
  #
  # `Raises` lists the domain exceptions themselves: OpenAPI documents what each maps to (`from`
  # in errors/, PaymentErrorHandlers for PaymentFailed).
  class OrdersEndpoint
    include Adornment::API::Endpoint[prefix: "/orders", tags: ["Orders"]]

    Post "/quote"
    Operation summary: "Price a cart", description: "Nothing is charged or reserved."
    Output QuoteResponse, description: "What the cart costs now"
    Raises RecordNotFound
    # {"items": [...]}
    Params lines: Body[List[OrderLineRequest], embed: true, alias: "items", min_items: 1, max_items: 20, description: "The cart"],
           orders: Dep[OrderRepository]
    def quote(lines:, orders:) = orders.quote(lines)

    Post "/"
    Operation summary: "Place an order", description: "Charges the payment method and takes the stock, both or neither."
    Output OrderResponse, status: 201, headers: { "Location" => String }, description: "The order, paid"
    Raises [RecordNotFound, OutOfStock, PaymentFailed]
    Params order: Body[CreateOrderRequest], orders: Dep[OrderRepository], payments: Dep[PaymentGateway],
           current: Security[RequireUser, scopes: ["orders"]], response: Response
    def create(order:, orders:, payments:, current:, response:)
      placed = orders.place(user: current.user, request: order, payments: payments)
      response.headers["Location"] = "/orders/#{placed.id}"
      placed
    end

    Get "/"
    Operation summary: "Your orders"
    Output [OrderResponse], description: "All of them, newest first"
    Params orders: Dep[OrderRepository], current: Security[RequireUser, scopes: ["orders"]]
    def index(orders:, current:) = orders.for(current.user)

    Get "/{id}"
    Operation summary: "Show one of your orders"
    Output OrderResponse
    Raises RecordNotFound
    Params id: Path[Integer, ge: 1], orders: Dep[OrderRepository], current: Security[RequireUser, scopes: ["orders"]]
    def show(id:, orders:, current:) = orders.find_for!(current.user, id)

    Post "/{id}/cancel"
    Operation summary: "Cancel an order"
    Output OrderResponse, description: "The order, cancelled; its items are back in stock"
    Raises [RecordNotFound, NotCancellable]
    Params id: Path[Integer, ge: 1], orders: Dep[OrderRepository], current: Security[RequireUser, scopes: ["orders"]]
    def cancel(id:, orders:, current:) = orders.cancel(orders.find_for!(current.user, id))
  end
end
