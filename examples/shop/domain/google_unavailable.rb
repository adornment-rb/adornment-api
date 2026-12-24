# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  # Google could not be asked about a token: it did not answer, or failed on its side.
  class GoogleUnavailable < DomainError; end
end
