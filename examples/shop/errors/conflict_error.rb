# frozen_string_literal: true

module Shop
  class ConflictError < Adornment::API::HTTPError[
    status: 409, code: "taken", description: "A name, email address, slug or SKU is in use already"
  ]
    Field String, description: "What is in use"
    attr_reader :value

    from(DuplicateValue) { |e| { value: e.value, detail: e.message } }
  end
end
