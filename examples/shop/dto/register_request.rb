# frozen_string_literal: true

module Shop
  # POST /users
  class RegisterRequest
    include Adornment::Model[extra: :forbid, description: "A new customer."]

    Field String, pattern: /\A[^@\s]+@[^@\s]+\z/, max_length: 254, description: "Unique, in any case", examples: ["dan@example.com"]
    attr_reader :email

    Field String, min_length: 1, max_length: 80, examples: ["Dan"]
    attr_reader :name

    Field String, min_length: 8, max_length: 128, examples: ["correct horse"]
    attr_reader :password
  end
end
