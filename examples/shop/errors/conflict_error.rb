# frozen_string_literal: true

module Shop
  class ConflictError < Adornment::API::HTTPError
    status 409
    code "taken"

    Field String
    attr_reader :value

    from(DuplicateValue) { |e| { value: e.value, detail: e.message } }
  end
end
