# frozen_string_literal: true

module Shop
  # GET /items: the query string, one parameter per field. Unknown keys are a 422.
  class ItemFiltersRequest
    include Adornment::Model[extra: :forbid]

    # A substring of the name, any case
    Field Optional[String], default: nil, max_length: 100
    attr_reader :q

    Field Optional[Integer], default: nil
    attr_reader :category_id

    Field Optional[Float], default: nil, ge: 0
    attr_reader :min_price

    Field Optional[Float], default: nil, ge: 0
    attr_reader :max_price

    Field String, default: "newest", in: %w[newest name price -price]
    attr_reader :sort
  end
end
