# frozen_string_literal: true

Shop.require_siblings(__FILE__, "payment_declined_error", "service_unavailable_error")

module Shop
  # A mapping that needs logic (`from` cannot choose): a failed payment is a 402, or a 503 when the
  # provider failed on its side. App[error_handlers: [PaymentErrorHandlers]] uses it.
  class PaymentErrorHandlers
    include Adornment::API::ErrorHandlers

    RETRY_AFTER = 30

    ExceptionHandler PaymentFailed, [PaymentDeclinedError, ServiceUnavailableError]
    def payment_failed(exc)
      return PaymentDeclinedError.new.with_detail(exc.message) unless exc.retryable?

      ServiceUnavailableError.new.with_detail(exc.message).with_headers("Retry-After" => RETRY_AFTER)
    end
  end
end
