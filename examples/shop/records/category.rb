# frozen_string_literal: true

module Shop
  # `parent_id`: nil for a top-level category.
  Category = Struct.new(:id, :name, :slug, :parent_id, keyword_init: true)
end
