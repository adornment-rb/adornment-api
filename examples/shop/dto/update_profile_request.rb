# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_request")

module Shop
  # PATCH /users/me. `addresses` replaces them all: a map of models, {"home": {...}, "office": {...}}.
  class UpdateProfileRequest
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil, min_length: 1, max_length: 80
    attr_reader :name

    Field Optional[Map[String, AddressRequest]], default: nil
    attr_reader :addresses
  end
end
