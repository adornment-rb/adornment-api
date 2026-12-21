# frozen_string_literal: true

module Shop
  # Builds the catalogue's resources as the JSON:API resource classes read them: an item with its
  # category (and that category's parents), its brand, its seller, its accessories (items too, one
  # level deep), and its reviews with their authors.
  class CatalogPresenter
    def initialize
      @categories = CategoryRepository.new
      @brands = BrandRepository.new
      @items = ItemRepository.new
      @users = UserRepository.new
      @reviews = ReviewRepository.new
    end

    # @param reviews [Boolean] whether to load the reviews; unloaded (nil) reviews have no linkage
    # @param accessories [Boolean] whether to load the accessories (an accessory's own are not)
    # @return [Hash]
    def item(item, reviews: true, accessories: true)
      { id: item.id, name: item.name, price: item.price, stock: item.stock, tags: item.tags, description: item.description,
        condition: item.condition, sku: item.sku, dimensions: item.dimensions&.to_h, available_from: item.available_from,
        category: item.category_id && category(item.category_id), brand: item.brand_id && @brands.find!(item.brand_id).to_h,
        seller: user(item.owner_id), accessories: accessories ? accessories(item) : nil, variants: variants(item),
        reviews: reviews ? @reviews.for(item).map { |review| review(review) } : nil }
    end

    # An item's meta ({CatalogItemMetaResponse}), whether or not its reviews are loaded.
    # @param item [CatalogItemResponse]
    # @return [Hash]
    def item_meta(item)
      ratings = @reviews.for(item).map(&:rating)
      { review_count: ratings.size, average_rating: ratings.empty? ? nil : (ratings.sum.to_f / ratings.size).round(2) }
    end

    private

    def variants(item)
      @items.variants_of(item).map { |variant| variant.to_h.slice(:id, :color, :size, :stock).merge(price: variant.price || item.price) }
    end

    # A deleted accessory is left out.
    def accessories(item)
      item.accessory_ids.filter_map { |id| @items.find(id) }.map { |accessory| item(accessory, reviews: false, accessories: false) }
    end

    def category(id)
      record = @categories.find!(id)
      { id: record.id, name: record.name, slug: record.slug, parent: record.parent_id && category(record.parent_id) }
    end

    def review(review) = review.to_h.slice(:id, :rating, :text, :created_at).merge(author: user(review.user_id))

    def user(id)
      user = @users.find(id)
      { id: user.id, name: user.name }
    end
  end
end
