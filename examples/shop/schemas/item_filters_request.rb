# frozen_string_literal: true

module Shop
  # GET /items: the query string, one parameter per field, with the field's description. Unknown
  # keys are a 422.
  class ItemFiltersRequest
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil, max_length: 100, description: "Part of the name, in any case"
    attr_reader :q

    Field Optional[Integer], default: nil, description: "Items of this category, not of its subcategories"
    attr_reader :category_id

    Field Optional[Float], default: nil, ge: 0, description: "In USD, whatever the `currency` cookie says"
    attr_reader :min_price

    Field Optional[Float], default: nil, ge: 0, description: "In USD, whatever the `currency` cookie says"
    attr_reader :max_price

    Field String, default: "newest", in: %w[newest name price -price], description: "`-price`: the highest price first"
    attr_reader :sort
  end
end
