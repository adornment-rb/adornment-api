# frozen_string_literal: true

module Shop
  # POST /items
  class CreateItemRequest
    include Adornment::Model[extra: :forbid]

    Field String, min_length: 1, max_length: 120
    attr_reader :name

    Field Float, gt: 0
    attr_reader :price

    Field Integer, default: 0, ge: 0
    attr_reader :stock

    Field List[String, max_length: 30], default: [], max_items: 10
    attr_reader :tags

    Field Optional[Integer], default: nil
    attr_reader :category_id
  end
end
