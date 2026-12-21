# frozen_string_literal: true

module Shop
  class OrderRepository
    def initialize
      @store = Store.instance
    end

    # @return [Array<Order>]
    def all = @store.orders.values

    # @return [Array<Order>] the user's orders, newest first
    def for(user) = @store.orders.values.select { |order| order.user_id == user.id }.sort_by { |order| -order.id }

    # Someone else's order is "not found" too: its existence is not revealed.
    # @raise [RecordNotFound]
    def find_for!(user, id)
      order = @store.orders[id]
      raise RecordNotFound.new("order", id) unless order && order.user_id == user.id

      order
    end

    # What the lines cost now, without placing anything.
    # @param lines [Array<#item_id, #quantity>]
    # @return [Hash] lines and total
    # @raise [RecordNotFound]
    def quote(lines)
      priced = lines.map do |line|
        item = @store.items.fetch(line.item_id) { raise RecordNotFound.new("item", line.item_id) }
        OrderLine.new(item_id: item.id, name: item.name, unit_price: item.price, quantity: line.quantity)
      end
      { lines: priced, total: priced.sum { |line| line.unit_price * line.quantity }.round(2) }
    end

    # Charges the payment and takes the stock in one step: a failed payment takes nothing.
    # @param request [CreateOrderRequest]
    # @raise [RecordNotFound, OutOfStock, PaymentFailed]
    def place(user:, request:, payments:)
      @store.synchronize do
        quoted = quote(request.lines)
        request.lines.each_with_index do |line, index|
          item = @store.items[line.item_id]
          raise OutOfStock.new(item.id, item.stock, line: index) if item.stock < line.quantity
        end
        payments.charge!(request.payment_method_id, quoted[:total])
        request.lines.each { |line| @store.items[line.item_id].stock -= line.quantity }
        shipping = address(request.shipping_address)
        id = @store.next_id(:orders)
        @store.orders[id] = Order.new(id: id, user_id: user.id, lines: quoted[:lines], total: quoted[:total], status: "paid",
                                      shipping_address: shipping, billing_address: address(request.billing_address) || shipping,
                                      created_at: Time.now.utc)
      end
    end

    # A paid order can be cancelled; its stock goes back to the items (those that still exist).
    # @raise [NotCancellable]
    def cancel(order)
      @store.synchronize do
        raise NotCancellable, order.status unless order.status == "paid"

        order.lines.each { |line| @store.items[line.item_id]&.then { |item| item.stock += line.quantity } }
        order.status = "cancelled"
        order
      end
    end

    private

    def address(request) = request && Address.new(line1: request.line1, city: request.city, zip: request.zip)
  end
end
