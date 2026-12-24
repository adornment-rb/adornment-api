# frozen_string_literal: true

module Shop
  class ReviewResponse
    include Adornment::Model[description: "A user's review of an item."]

    Field Integer
    attr_reader :id

    Field Integer
    attr_reader :item_id

    Field Integer, description: "Its author"
    attr_reader :user_id

    Field Integer, description: "1 to 5"
    attr_reader :rating

    Field String
    attr_reader :text

    Field Time
    attr_reader :created_at
  end
end
