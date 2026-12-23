# frozen_string_literal: true

module Shop
  # The catalogue as JSON:API (application/vnd.api+json), for partners whose clients speak it:
  # documents whose items relate to their category (and its parents), brand, seller, accessories
  # (other items) and reviews (and their authors); `include` (nested with dots) and `fields[TYPE]`
  # (`selection: true`); declared meta on a page of items and on every item; pagination; and
  # JSON:API request documents to create and replace an item, with to-one and to-many
  # relationships, an object attribute and an idempotency key.
  class CatalogEndpoint
    include Adornment::API::Endpoint[prefix: "/catalog", tags: ["Catalog"]]

    # The documents' member names: JSON:API's dashed convention (`available-from`), while the
    # rest of the shop keeps the Ruby names (ShopApp's casing is the default, `:declared`).
    # Every Output and Body below names it.
    CASING = :kebab

    Get "/items"
    Operation summary: "List items (JSON:API)",
              description: "A page of items (`page[number]`, `page[size]`), described by the document's meta. " \
                           "Reviews are loaded only when included (`?include=reviews.author`); their count and " \
                           "average rating are in each item's meta either way."
    Output JSONAPI[[CatalogItemResponse], meta: CatalogPageMetaResponse], selection: true, casing: CASING
    Params number: Query[Integer, alias: "page[number]", default: 1, ge: 1, le: 100_000],
           size: Query[Integer, alias: "page[size]", default: 20, ge: 1, le: 100],
           items: Dep[ItemRepository], presenter: Dep[CatalogPresenter], request: Request
    def index(number:, size:, items:, presenter:, request:)
      # nil without include/fields; reviews are loaded only when included
      reviews = Adornment::API::JSONAPI.selection(request)&.include&.key?(:reviews) || false
      all = items.all
      page = all.drop((number - 1) * size).first(size)
      document(page.map { |item| presenter.item(item, reviews: reviews) }, presenter,
               meta: { page: number, per_page: size, total: all.size, pages: (all.size + size - 1) / size })
    end

    Get "/items/{id}"
    Operation summary: "Show an item (JSON:API)",
              description: "`?include=category.parent,seller,reviews.author&fields[items]=name,price,reviews`."
    Output JSONAPI[CatalogItemResponse], selection: true, casing: CASING
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], items: Dep[ItemRepository], presenter: Dep[CatalogPresenter]
    def show(id:, items:, presenter:)
      document(presenter.item(items.find!(id)), presenter)
    end

    Get "/brands"
    Operation summary: "List brands (JSON:API)", description: "What an item's brand relationship may link to."
    Output JSONAPI[[CatalogBrandResponse]], casing: CASING
    Params brands: Dep[BrandRepository]
    def list_brands(brands:)
      brands.all.map(&:to_h) # a short list: no meta declared, none written
    end

    Post "/items"
    Operation summary: "Sell an item (JSON:API)",
              description: "Attributes in `data.attributes` (`dimensions` is an object). The category, brand and accessories " \
                           "(other items sold with this one) exist already: `data.relationships` links them by type and id " \
                           "(404 for one that does not exist). The variants are new: each is linked under an id of the " \
                           "client's choosing and sent whole in `included`. A repeated `Idempotency-Key` answers with the " \
                           "item the first request created, and creates no other. `include` and `fields[TYPE]` shape the " \
                           "answer as on GET."
    Output JSONAPI[CatalogItemResponse], status: 201, headers: { "Location" => String }, selection: true, casing: CASING
    Raises [NotFoundError, ConflictError]
    Params item: Body[JSONAPI[CatalogItemRequest], casing: CASING],
           idempotency_key: Header[Optional[String], default: nil, alias: "Idempotency-Key", min_length: 8, max_length: 64,
                                                     description: "Retries with the same key create the item once."],
           items: Dep[ItemRepository], relationships: Dep[CatalogRelationships], presenter: Dep[CatalogPresenter],
           current: Security[RequireUser, scopes: ["items"]], response: Response
    def create(item:, idempotency_key:, items:, relationships:, presenter:, current:, response:)
      created = items.create(owner: current.user, idempotency_key: idempotency_key, **attributes(item), **relationships.resolve(item))
      response.headers["Location"] = "/catalog/items/#{created.id}"
      document(presenter.item(created), presenter)
    end

    Put "/items/{id}"
    Operation summary: "Replace an item (JSON:API)",
              description: "Every attribute and relationship is replaced: what the document leaves out takes its " \
                           "default (no stock, no tags, no category, brand, accessories or variants). `data.id` must be the item's " \
                           "id (409 otherwise); an item is not its own accessory (422). Owner or admin."
    Output JSONAPI[CatalogItemResponse], selection: true, casing: CASING
    Raises [NotFoundError, ForbiddenError, ConflictError, IdMismatchError, InvalidRelationshipError]
    Params id: Path[Integer, ge: 1], item: Body[JSONAPI[ReplaceCatalogItemRequest], casing: CASING], items: Dep[ItemRepository],
           relationships: Dep[CatalogRelationships], presenter: Dep[CatalogPresenter], current: Security[RequireUser, scopes: ["items"]]
    def replace(id:, item:, items:, relationships:, presenter:, current:)
      raise IdMismatchError.new.with_detail("data.id is #{item.id}, the URL names item #{id}").at(:item, :id) unless item.id == id.to_s

      record = items.find!(id)
      raise ForbiddenError, "Only the owner or an admin may change item #{id}" unless current.user.may_edit?(record)

      replaced = items.update(record, **attributes(item), **relationships.resolve(item, item_id: id))
      document(presenter.item(replaced), presenter)
    end

    private

    # The item's attributes as the repository stores them.
    def attributes(item)
      item.to_h.slice(:name, :price, :stock, :tags, :description, :condition, :sku, :available_from)
          .merge(dimensions: item.dimensions && Dimensions.new(**item.dimensions.to_h))
    end

    # A document with every item's meta (its review summary), included ones too.
    def document(data, presenter, meta: nil)
      Adornment::API::JSONAPI::Response.new(data: data, meta: meta, resource_meta: { "items" => -> (item) { presenter.item_meta(item) } })
    end
  end
end
