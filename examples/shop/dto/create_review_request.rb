# frozen_string_literal: true

module Shop
  class CreateReviewRequest
    include Adornment::Model[extra: :forbid]

    Field Integer, ge: 1, le: 5
    attr_reader :rating

    Field String, default: "", max_length: 2000
    attr_reader :text
  end
end
