# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  # The payment provider did not charge. `retryable?`: it failed on its side, try again later.
  class PaymentFailed < DomainError
    def initialize(message, retryable:)
      @retryable = retryable
      super(message)
    end

    def retryable? = @retryable
  end
end
