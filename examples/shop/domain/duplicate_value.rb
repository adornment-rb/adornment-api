# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  # A unique value (an item name, a category slug, an email) that is already in use.
  class DuplicateValue < DomainError
    attr_reader :value

    def initialize(value)
      @value = value
      super("#{value} is already taken")
    end
  end
end
