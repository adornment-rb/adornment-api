# frozen_string_literal: true

module Shop
  # POST /items
  class CreateItemRequest
    include Adornment::Model[extra: :forbid, description: "An item to sell."]

    Field String, min_length: 1, max_length: 120, description: "Unique in the catalogue, in any case", examples: ["Floor lamp"]
    attr_reader :name

    Field Float, gt: 0, description: "In USD", examples: [59.9]
    attr_reader :price

    Field Integer, default: 0, ge: 0, description: "How many there are to sell", examples: [5]
    attr_reader :stock

    Field List[String, max_length: 30], default: [], max_items: 10, examples: [%w[lamp led]]
    attr_reader :tags

    Field Optional[Integer], default: nil, description: "The category it is listed in", examples: [1]
    attr_reader :category_id
  end
end
