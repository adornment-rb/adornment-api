# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  # A relationship that links to a resource it may not link to (an item as its own accessory).
  class InvalidLink < DomainError
    # @return [Symbol] the relationship
    # @return [Integer, nil] the place of the link in a to-many relationship
    attr_reader :relationship, :index

    def initialize(relationship, index, message)
      @relationship = relationship
      @index = index
      super(message)
    end
  end
end
