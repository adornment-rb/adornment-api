# frozen_string_literal: true

module Shop
  class AddressResponse
    include Adornment::Model[description: "A postal address."]

    Field String, description: "Street and house number"
    attr_reader :line1

    Field String
    attr_reader :city

    Field String
    attr_reader :zip
  end
end
