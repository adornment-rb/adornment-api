# frozen_string_literal: true

module Shop
  # POST /categories: a category and, recursively, its subcategories.
  class CreateCategoryRequest
    include Adornment::Model[extra: :forbid, description: "A category to create, with its subcategories."]

    Field String, min_length: 1, max_length: 60, examples: ["Floor lamps"]
    attr_reader :name

    Field String, pattern: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, max_length: 60,
                  description: "Its name in URLs, unique: lowercase words joined by `-`", examples: ["floor-lamps"]
    attr_reader :slug

    # The class itself: any depth
    Field List[CreateCategoryRequest], default: -> { [] }, max_items: 20, description: "Its subcategories, created with it",
                                       examples: [[{ name: "Reading lamps", slug: "reading-lamps" }]]
    attr_reader :children
  end
end
