# frozen_string_literal: true

module Shop
  class ReportResponse
    include Adornment::Model[description: "What a visitor reports about an item."]

    Field Integer
    attr_reader :id

    Field Integer
    attr_reader :item_id

    Field String
    attr_reader :reason

    Field String, description: "In the visitor's words; may be empty"
    attr_reader :note

    Field Time
    attr_reader :created_at
  end
end
