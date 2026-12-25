# frozen_string_literal: true

Shop.require_siblings(__FILE__, "address_response")

module Shop
  # Never the password digest or the API key.
  class UserResponse
    include Adornment::Model[description: "A user, as they and the admins see them."]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :email

    Field String
    attr_reader :name

    Field String, in: %w[admin customer]
    attr_reader :role

    Field Map[String, AddressResponse], description: "By the name the user gave each, such as `home`"
    attr_reader :addresses
  end
end
