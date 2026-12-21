# frozen_string_literal: true

module Shop
  class ItemRepository
    SORTS = {
      "newest" => -> (items) { items.sort_by { |item| -item.id } },
      "name" => -> (items) { items.sort_by { |item| item.name.downcase } },
      "price" => -> (items) { items.sort_by(&:price) },
      "-price" => -> (items) { items.sort_by { |item| -item.price } }
    }.freeze

    def initialize
      @store = Store.instance
    end

    # @param filters [ItemFiltersRequest]
    # @param tags [Array<String>] every one of them
    # @return [Array(Array<Item>, Integer)] the page's items and how many match in all
    def search(filters, page:, per_page:, tags: [])
      found = @store.items.values.select { |item| matches?(item, filters) && (tags - item.tags).empty? }
      [SORTS.fetch(filters.sort).call(found).drop((page - 1) * per_page).first(per_page), found.size]
    end

    # @return [Array<Item>] by id
    def all = @store.items.values.sort_by(&:id)

    # What an item has when its creator does not say.
    DETAILS = { description: nil, condition: "new", sku: nil, dimensions: nil, available_from: nil, brand_id: nil,
                accessory_ids: [].freeze }.freeze

    # @raise [RecordNotFound]
    def find!(id) = @store.items.fetch(id) { raise RecordNotFound.new("item", id) }

    # @return [Item, nil]
    def find(id) = @store.items[id]

    # @return [Array<Variant>] the item's variants, in the order they were given
    def variants_of(item) = @store.variants.each_value.select { |variant| variant.item_id == item.id }

    # @param idempotency_key [String, nil] the owner's earlier request with this key created the
    #   item returned; no other is created
    # @param variants [Array<Hash>] `color:`, `size:`, `stock:`, `price:` each
    # @param details [Hash] keys of {DETAILS}
    # @raise [DuplicateValue] when the name or SKU is taken
    def create(owner:, name:, price:, stock:, tags:, category_id:, idempotency_key: nil, variants: [], **details)
      @store.synchronize do
        earlier = idempotency_key && @store.idempotency_keys[[owner.id, idempotency_key]]
        next @store.items[earlier] if earlier && @store.items.key?(earlier)

        details = DETAILS.merge(details)
        ensure_unique!(name)
        ensure_unique_sku!(details[:sku])
        id = @store.next_id(:items)
        @store.idempotency_keys[[owner.id, idempotency_key]] = id if idempotency_key
        item = @store.items[id] = Item.new(id: id, name: name, price: price, stock: stock, tags: tags, category_id: category_id,
                                           owner_id: owner.id, image: nil, created_at: Time.now.utc, **details)
        replace_variants(item, variants)
        item
      end
    end

    # @param changes [Hash] only the attributes to change; `variants:` replaces them all
    # @raise [DuplicateValue] when a new name or SKU is taken
    def update(item, changes)
      @store.synchronize do
        ensure_unique!(changes[:name], except: item) if changes.key?(:name)
        ensure_unique_sku!(changes[:sku], except: item) if changes.key?(:sku)
        changes.each { |attribute, value| attribute == :variants ? replace_variants(item, value) : item[attribute] = value }
        item
      end
    end

    def delete(item)
      @store.synchronize do
        replace_variants(item, [])
        @store.items.delete(item.id)
      end
    end

    def attach_image(item, image) = (item.image = image)

    private

    def matches?(item, filters)
      (filters.q.nil? || item.name.downcase.include?(filters.q.downcase)) &&
        (filters.category_id.nil? || item.category_id == filters.category_id) &&
        (filters.min_price.nil? || item.price >= filters.min_price) &&
        (filters.max_price.nil? || item.price <= filters.max_price)
    end

    def ensure_unique!(name, except: nil)
      taken = @store.items.each_value.any? { |item| !item.equal?(except) && item.name.casecmp?(name) }
      raise DuplicateValue, name if taken
    end

    def replace_variants(item, variants)
      @store.variants.delete_if { |_id, variant| variant.item_id == item.id }
      variants.each do |attributes|
        id = @store.next_id(:variants)
        @store.variants[id] = Variant.new(id: id, item_id: item.id, **attributes)
      end
    end

    def ensure_unique_sku!(sku, except: nil)
      raise DuplicateValue, sku if sku && @store.items.each_value.any? { |item| !item.equal?(except) && item.sku == sku }
    end
  end
end
