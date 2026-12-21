# frozen_string_literal: true

module Shop
  class ReportResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field Integer
    attr_reader :item_id

    Field String
    attr_reader :reason

    Field String
    attr_reader :note

    Field Time
    attr_reader :created_at
  end
end
