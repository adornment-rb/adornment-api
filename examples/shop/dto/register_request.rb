# frozen_string_literal: true

module Shop
  # POST /users
  class RegisterRequest
    include Adornment::Model[extra: :forbid]

    Field String, pattern: /\A[^@\s]+@[^@\s]+\z/, max_length: 254
    attr_reader :email

    Field String, min_length: 1, max_length: 80
    attr_reader :name

    Field String, min_length: 8, max_length: 128
    attr_reader :password
  end
end
