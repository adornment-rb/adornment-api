# frozen_string_literal: true

module Shop
  # The catalogue. Reading is public; selling needs a signed-in user (a token needs the "items"
  # scope), and an item can be changed by its owner or an admin (checked in the actions).
  class ItemsEndpoint
    include Adornment::API::Endpoint[prefix: "/items", tags: ["Items"]]

    IMAGE_TYPES = %w[image/png image/jpeg image/webp].freeze

    Get "/"
    Operation summary: "Search items", description: "Filters, sorting and pages."
    Output ItemPageResponse, headers: { "X-Request-ID" => String }, description: "A page of the items that match; none is no error"
    Params filters: Query[ItemFiltersRequest],
           tags: Query[List[String], alias: "tag", default: [], max_items: 5, description: "Items with all of these: `?tag=a&tag=b`"],
           page: Query[Integer, default: 1, ge: 1, le: 100_000],
           per_page: Query[Integer, default: 20, ge: 1, le: 100],
           request_id: Header[Optional[String], default: nil, alias: "X-Request-ID", max_length: 64,
                                                description: "Sent back in the response; one is made up without it"],
           currency: Cookie[String, default: "USD", in: CurrencyConverter::RATES.keys, description: "What prices are shown in"],
           items: Dep[ItemRepository], converter: Dep[CurrencyConverter], response: Response
    def index(filters:, tags:, page:, per_page:, request_id:, currency:, items:, converter:, response:)
      response.headers["X-Request-ID"] = request_id || SecureRandom.uuid
      found, total = items.search(filters, page: page, per_page: per_page, tags: tags)
      priced = found.map { |item| item.to_h.merge(price: converter.convert(item.price, currency)) }
      { items: priced, meta: { page: page, per_page: per_page, total: total, currency: currency } }
    end

    Get "/export.csv"
    Operation summary: "Export the catalogue as CSV"
    Output File, type: "text/csv", description: "A line of column names, then a line for each item"
    Params items: Dep[ItemRepository]
    def export(items:)
      rows = items.all.map { |item| [item.id, item.name, item.price, item.stock].join(",") }
      ["id,name,price,stock", *rows].join("\n") << "\n"
    end

    Get "/{id}"
    Operation summary: "Show an item"
    Output ItemResponse, headers: { "ETag" => String }, description: "The item. Send its `ETag` in `If-None-Match` the next time."
    Output nil, status: 304, headers: { "ETag" => String }, description: "The item is as it was when you got this `ETag`"
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], if_none_match: Header[List[String], alias: "If-None-Match", default: []],
           items: Dep[ItemRepository], response: Response
    def show(id:, if_none_match:, items:, response:)
      item = items.find!(id)
      etag = %("#{Digest::SHA256.hexdigest(item.to_h.to_s)[0, 16]}")
      response.headers["ETag"] = etag
      return item unless if_none_match.include?(etag) || if_none_match.include?("*")

      response.status = 304
      nil
    end

    Get "/{id}/permalink"
    Operation summary: "Redirect to an item", deprecated: true
    Output Redirect, status: 301, description: "To `/items/{id}`"
    Params id: Path[Integer, ge: 1]
    def permalink(id:) = "/items/#{id}"

    Post "/"
    Operation summary: "Sell an item"
    Output ItemResponse, status: 201, headers: { "Location" => String }
    Raises [NotFoundError, ConflictError]
    Params item: Body[CreateItemRequest], items: Dep[ItemRepository], categories: Dep[CategoryRepository],
           current: Security[RequireUser, scopes: ["items"]], response: Response
    def create(item:, items:, categories:, current:, response:)
      categories.find!(item.category_id) if item.category_id
      created = items.create(owner: current.user, name: item.name, price: item.price, stock: item.stock, tags: item.tags,
                             category_id: item.category_id)
      response.headers["Location"] = "/items/#{created.id}"
      created
    end

    Patch "/{id}"
    Operation summary: "Change an item", description: "Owner or admin."
    Output ItemResponse, description: "The item, changed"
    Raises [NotFoundError, ForbiddenError, ConflictError]
    Params id: Path[Integer, ge: 1], changes: Body[UpdateItemRequest], items: Dep[ItemRepository],
           categories: Dep[CategoryRepository], current: Security[RequireUser, scopes: ["items"]]
    def update(id:, changes:, items:, categories:, current:)
      item = editable(items, id, current.user)
      categories.find!(changes.category_id) if changes.category_id
      items.update(item, changes.changes)
    end

    Delete "/{id}"
    Operation summary: "Remove an item", description: "Owner or admin."
    Output nil, status: 204, description: "Removed"
    Raises [NotFoundError, ForbiddenError]
    Params id: Path[Integer, ge: 1], items: Dep[ItemRepository], current: Security[RequireUser, scopes: ["items"]]
    def destroy(id:, items:, current:)
      items.delete(editable(items, id, current.user))
      nil
    end

    Put "/{id}/image"
    Operation summary: "Upload an item's image", description: "PNG, JPEG or WebP. Owner or admin."
    Output ImageResponse, description: "The image; it replaces the one before"
    Raises [NotFoundError, ForbiddenError, UnsupportedImageError]
    Params id: Path[Integer, ge: 1], image: Upload, alt: Form[Optional[String], default: nil, max_length: 200, description: "What it shows"],
           items: Dep[ItemRepository], current: Security[RequireUser, scopes: ["items"]]
    def upload_image(id:, image:, alt:, items:, current:)
      item = editable(items, id, current.user)
      raise UnsupportedImageError.new(content_type: image.content_type.to_s).at(:image) unless IMAGE_TYPES.include?(image.content_type)

      items.attach_image(item, Image.new(filename: image.filename, content_type: image.content_type, size: image.size, alt: alt))
    end

    private

    def editable(items, id, user)
      item = items.find!(id)
      raise ForbiddenError, "Only the owner or an admin may change item #{id}" unless user.may_edit?(item)

      item
    end
  end
end
