# frozen_string_literal: true

module Shop
  # A user, as everyone else sees it.
  class PublicUserResponse
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end
end
