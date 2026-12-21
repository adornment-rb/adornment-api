# frozen_string_literal: true

module Shop
  class CategoryResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field String
    attr_reader :slug

    Field Optional[Integer]
    attr_reader :parent_id
  end
end
