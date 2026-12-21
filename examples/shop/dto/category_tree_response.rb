# frozen_string_literal: true

module Shop
  # A category with its subcategories, recursively (GET /categories/tree).
  class CategoryTreeResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String
    attr_reader :slug

    Field List[CategoryTreeResponse]
    attr_reader :children
  end
end
