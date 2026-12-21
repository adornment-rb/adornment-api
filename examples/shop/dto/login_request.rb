# frozen_string_literal: true

module Shop
  # POST /auth/login
  class LoginRequest
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :email

    Field String
    attr_reader :password
  end
end
