# frozen_string_literal: true

module Shop
  class AddressRequest
    include Adornment::Model[extra: :forbid, description: "A postal address."]

    Field String, min_length: 1, max_length: 100, description: "Street and house number", examples: ["1 Main St"]
    attr_reader :line1

    Field String, min_length: 1, max_length: 60, examples: ["Kyiv"]
    attr_reader :city

    Field String, pattern: /\A\d{5}\z/, description: "Five digits", examples: ["01001"]
    attr_reader :zip
  end
end
