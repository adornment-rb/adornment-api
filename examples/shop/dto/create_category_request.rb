# frozen_string_literal: true

module Shop
  # POST /categories: a category and, recursively, its subcategories.
  class CreateCategoryRequest
    include Adornment::Model[extra: :forbid]

    Field String, min_length: 1, max_length: 60
    attr_reader :name

    # URL-safe: lowercase words joined by -
    Field String, pattern: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, max_length: 60
    attr_reader :slug

    # The class itself: any depth
    Field List[CreateCategoryRequest], default: -> { [] }, max_items: 20
    attr_reader :children
  end
end
