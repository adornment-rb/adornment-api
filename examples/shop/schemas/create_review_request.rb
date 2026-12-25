# frozen_string_literal: true

module Shop
  class CreateReviewRequest
    include Adornment::Model[extra: :forbid, description: "A review to write."]

    Field Integer, ge: 1, le: 5, description: "5 is the best", examples: [5]
    attr_reader :rating

    Field String, default: "", max_length: 2000, examples: ["Bright, and it dims."]
    attr_reader :text
  end
end
