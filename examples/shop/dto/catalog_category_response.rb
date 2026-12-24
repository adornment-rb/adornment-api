# frozen_string_literal: true

module Shop
  # JSON:API resources (/catalog): a resource model names its type; a field whose type is another
  # resource is a relationship, every other field but the id an attribute.
  class CatalogCategoryResponse
    include Adornment::Model[description: "A category of the catalogue."]
    include Adornment::API::JSONAPI::Resource[type: "categories"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String, description: "Its name in URLs", examples: ["lighting"]
    attr_reader :slug

    # To-one, to the same type: `include=category.parent.parent` walks up the tree.
    Field Optional[CatalogCategoryResponse], default: nil, description: "The category it belongs to; null for a top-level one"
    attr_reader :parent
  end
end
