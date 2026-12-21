# frozen_string_literal: true

module Shop
  class CategoryRepository
    def initialize
      @store = Store.instance
    end

    # @return [Array<Category>] by name
    def all = @store.categories.values.sort_by(&:name)

    # @raise [RecordNotFound]
    def find!(id) = @store.categories.fetch(id) { raise RecordNotFound.new("category", id) }

    # @return [Array<Hash>] the top-level categories, each with its children, recursively
    def tree(parent_id = nil)
      all.select { |category| category.parent_id == parent_id }
         .map { |category| category.to_h.merge(children: tree(category.id)) }
    end

    # Creates a category and its subcategories (a CreateCategoryRequest tree), all or none.
    # @return [Hash] the created tree
    # @raise [DuplicateValue] when a slug is taken
    def create(request, parent_id: nil)
      @store.synchronize do
        slugs = slugs_of(request)
        taken = slugs.find { |slug| slugs.count(slug) > 1 || @store.categories.each_value.any? { |c| c.slug == slug } }
        raise DuplicateValue, taken if taken

        insert(request, parent_id)
      end
    end

    private

    def slugs_of(request) = [request.slug, *request.children.flat_map { |child| slugs_of(child) }]

    def insert(request, parent_id)
      id = @store.next_id(:categories)
      category = @store.categories[id] = Category.new(id: id, name: request.name, slug: request.slug, parent_id: parent_id)
      category.to_h.merge(children: request.children.map { |child| insert(child, id) })
    end
  end
end
