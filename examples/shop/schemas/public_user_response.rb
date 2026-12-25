# frozen_string_literal: true

module Shop
  class PublicUserResponse
    include Adornment::Model[extra: :forbid, description: "A user, as everyone else sees them."]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end
end
