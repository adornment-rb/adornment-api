# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_request")

module Shop
  # PATCH /users/me. `addresses` is a map of models.
  class UpdateProfileRequest
    include Adornment::Model[extra: :forbid, description: "What to change: a field that is left out, or null, keeps its value."]

    Field Optional[String], default: nil, min_length: 1, max_length: 80
    attr_reader :name

    Field Optional[Map[String, AddressRequest]], default: nil, description: "By a name of your choosing. Replaces them all.",
                                                 examples: [{ home: { line1: "1 Main St", city: "Kyiv", zip: "01001" } }]
    attr_reader :addresses
  end
end
