# frozen_string_literal: true

module Shop
  class ReviewResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field Integer
    attr_reader :item_id

    Field Integer
    attr_reader :user_id

    Field Integer
    attr_reader :rating

    Field String
    attr_reader :text

    Field Time
    attr_reader :created_at
  end
end
