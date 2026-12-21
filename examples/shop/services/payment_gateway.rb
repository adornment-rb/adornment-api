# frozen_string_literal: true

module Shop
  # A stand-in for a payment provider. Its test payment methods follow Stripe's: `pm_card_declined`
  # is declined, `pm_card_processing_error` fails on the provider's side, any other `pm_...` is charged.
  class PaymentGateway
    DECLINED = "pm_card_declined"
    PROCESSING_ERROR = "pm_card_processing_error"

    # @return [String] the charge's id
    # @raise [PaymentFailed]
    def charge!(payment_method_id, amount)
      amount = format("%.2f", amount)
      raise PaymentFailed.new("The card was declined (#{amount} not charged)", retryable: false) if payment_method_id == DECLINED
      raise PaymentFailed.new("The payment provider failed (#{amount} not charged)", retryable: true) if payment_method_id == PROCESSING_ERROR

      "ch_#{SecureRandom.hex(8)}"
    end
  end
end
