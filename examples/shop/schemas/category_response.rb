# frozen_string_literal: true

module Shop
  class CategoryResponse
    include Adornment::Model[description: "A category of the catalogue."]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String, description: "Its name in URLs", examples: ["lighting"]
    attr_reader :slug

    Field Optional[Integer], description: "The category it belongs to; null for a top-level one"
    attr_reader :parent_id
  end
end
