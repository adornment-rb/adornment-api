# frozen_string_literal: true

module Shop
  # PATCH /items/{id}: a partial update. An absent (or null) field keeps its value.
  class UpdateItemRequest
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil, min_length: 1, max_length: 120
    attr_reader :name

    Field Optional[Float], default: nil, gt: 0
    attr_reader :price

    Field Optional[Integer], default: nil, ge: 0
    attr_reader :stock

    Field Optional[List[String, max_length: 30]], default: nil, max_items: 10
    attr_reader :tags

    Field Optional[Integer], default: nil
    attr_reader :category_id

    # @return [Hash] the fields that were sent, for the repository
    def changes = { name: name, price: price, stock: stock, tags: tags, category_id: category_id }.compact
  end
end
