# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_response")

module Shop
  # A user, as they and the admins see it: never the password digest or the API key.
  class UserResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :email

    Field String
    attr_reader :name

    Field String, in: %w[admin customer]
    attr_reader :role

    Field Map[String, AddressResponse]
    attr_reader :addresses
  end
end
