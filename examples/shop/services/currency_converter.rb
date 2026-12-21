# frozen_string_literal: true

module Shop
  # Prices are stored in USD; a visitor sees them in the currency of their `currency` cookie.
  class CurrencyConverter
    RATES = { "USD" => 1.0, "EUR" => 0.92, "UAH" => 41.5 }.freeze

    # @return [Float]
    def convert(usd, to) = (usd * RATES.fetch(to)).round(2)
  end
end
