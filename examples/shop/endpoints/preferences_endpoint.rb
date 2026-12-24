# frozen_string_literal: true

module Shop
  class PreferencesEndpoint
    include Adornment::API::Endpoint[prefix: "/preferences", tags: ["Preferences"]]

    Put "/currency"
    Operation summary: "Choose the currency prices are shown in"
    Output nil, status: 204, description: "The `currency` cookie is set"
    Params currency: Body[String, embed: true, in: CurrencyConverter::RATES.keys, examples: ["EUR"]], response: Response # {"currency": "EUR"}
    def currency(currency:, response:)
      response.set_cookie("currency", value: currency, path: "/", same_site: :lax, max_age: 365 * 24 * 3600)
      nil
    end
  end
end
