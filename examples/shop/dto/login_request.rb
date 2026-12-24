# frozen_string_literal: true

module Shop
  # POST /auth/login
  class LoginRequest
    include Adornment::Model[extra: :forbid, description: "An account's email address and password."]

    Field String, examples: ["ann@example.com"]
    attr_reader :email

    Field String, examples: ["secret"]
    attr_reader :password
  end
end
