# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  class OutOfStock < DomainError
    # @return [Integer] the index of the order line that asked for too many
    attr_reader :item_id, :available, :line

    def initialize(item_id, available, line: 0)
      @item_id = item_id
      @available = available
      @line = line
      super("Only #{available} left of item #{item_id}")
    end
  end
end
