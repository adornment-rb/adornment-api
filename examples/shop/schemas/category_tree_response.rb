# frozen_string_literal: true

module Shop
  # GET /categories/tree: the class itself is the type of its children.
  class CategoryTreeResponse
    include Adornment::Model[description: "A category with its subcategories."]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String, description: "Its name in URLs", examples: ["lighting"]
    attr_reader :slug

    Field List[CategoryTreeResponse], description: "Its subcategories, with theirs"
    attr_reader :children
  end
end
