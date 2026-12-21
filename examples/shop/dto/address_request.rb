# frozen_string_literal: true

module Shop
  class AddressRequest
    include Adornment::Model[extra: :forbid]

    Field String, min_length: 1, max_length: 100
    attr_reader :line1

    Field String, min_length: 1, max_length: 60
    attr_reader :city

    Field String, pattern: /\A\d{5}\z/
    attr_reader :zip
  end
end
