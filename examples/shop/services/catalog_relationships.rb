# frozen_string_literal: true

module Shop
  # Resolves the relationships of a JSON:API item document: the links to existing records must
  # each find one (RecordNotFound, a 404, otherwise), an item is not its own accessory, and the new
  # variants differ in colour and size.
  class CatalogRelationships
    def initialize
      @categories = CategoryRepository.new
      @brands = BrandRepository.new
      @items = ItemRepository.new
    end

    # @param item [CatalogItemRequest]
    # @param item_id [Integer, nil] the item being replaced
    # @return [Hash] `category_id:`, `brand_id:`, `accessory_ids:` (each once, in order) and
    #   `variants:` (attributes to create them with)
    # @raise [RecordNotFound, InvalidLink]
    def resolve(item, item_id: nil)
      { category_id: item.category && @categories.find!(item.category.id).id,
        brand_id: item.brand && @brands.find!(item.brand.id).id,
        accessory_ids: item.accessories.each_with_index.map { |ref, index| accessory(ref.id, item_id, index) }.uniq,
        variants: variants(item.variants) }
    end

    private

    # A variant linked twice (one resource in `included`) is created once.
    def variants(variants)
      seen = {}
      variants.each_with_index.filter_map do |variant, index|
        next if seen.key?(variant.id)

        option = [variant.color.downcase, variant.size]
        raise InvalidLink.new(:variants, index, "Variant #{option.compact.join('/')} is listed twice") if seen.value?(option)

        seen[variant.id] = option
        variant.to_h.slice(:color, :size, :stock, :price)
      end
    end

    def accessory(id, item_id, index)
      raise InvalidLink.new(:accessories, index, "Item #{id} cannot be its own accessory") if id == item_id

      @items.find!(id).id
    end
  end
end
