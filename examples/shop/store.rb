# frozen_string_literal: true

require "digest"
require "monitor"

module Shop
  # The shop's data, in memory. A real app keeps it in a database; the repositories are the only
  # code that touches it, through Store.instance. `synchronize` is reentrant, so a repository can
  # group several steps.
  class Store
    include MonitorMixin

    # Plain SHA-256 keeps the example dependency-free; use bcrypt or argon2 in real code.
    def self.digest(password) = Digest::SHA256.hexdigest(password)

    class << self
      # @return [Store] the one store (a new one after a reload of this file)
      attr_reader :instance
    end

    attr_reader :users, :categories, :brands, :items, :variants, :orders, :reviews, :reports, :tokens, :failed_logins, :idempotency_keys

    # Read-only mode: writes answer 503 (AdminEndpoint turns it on and off).
    attr_accessor :read_only

    def initialize
      super
      reset!
    end

    # Empties the store and seeds it: two users (ann is an admin; bob has an API key and a home
    # address), two categories, two brands, two items.
    def reset!
      synchronize do
        @ids = Hash.new(0)
        @users = {}
        @categories = {}
        @brands = {}
        @items = {}
        @variants = {}
        @orders = {}
        @reviews = {}
        @reports = {}
        @tokens = {}
        @read_only = false
        @failed_logins = Hash.new(0)
        @idempotency_keys = {} # [owner id, Idempotency-Key] => item id
        seed
      end
    end

    def next_id(table) = synchronize { @ids[table] += 1 }

    private

    def seed
      add(:users, User, email: "ann@example.com", name: "Ann", password_digest: Store.digest("secret"), role: "admin",
                        api_key: nil, addresses: {})
      add(:users, User, email: "bob@example.com", name: "Bob", password_digest: Store.digest("secret"), role: "customer",
                        api_key: "key-bob", addresses: { "home" => Address.new(line1: "1 Main St", city: "Kyiv", zip: "01001") })
      lighting = add(:categories, Category, name: "Lighting", slug: "lighting", parent_id: nil)
      furniture = add(:categories, Category, name: "Furniture", slug: "furniture", parent_id: nil)
      lumen = add(:brands, Brand, name: "Lumen", country: "DE")
      nordic = add(:brands, Brand, name: "Nordic Oak", country: "SE")
      add(:items, Item, name: "Desk lamp", price: 24.5, stock: 3, tags: %w[desk led], category_id: lighting.id, owner_id: 1,
                        image: nil, created_at: Time.utc(2026, 1, 1), description: "A dimmable LED lamp.", condition: "new",
                        sku: "LMN-DESK-1", dimensions: Dimensions.new(width_cm: 15.0, height_cm: 45.0, depth_cm: 15.0, weight_g: 900),
                        available_from: nil, brand_id: lumen.id, accessory_ids: [])
      add(:items, Item, name: "Oak chair", price: 120.0, stock: 1, tags: %w[oak], category_id: furniture.id, owner_id: 1,
                        image: nil, created_at: Time.utc(2026, 1, 2), description: nil, condition: "used", sku: nil, dimensions: nil,
                        available_from: nil, brand_id: nordic.id, accessory_ids: [1])
    end

    def add(table, klass, **attributes)
      record = klass.new(id: next_id(table), **attributes)
      instance_variable_get(:"@#{table}")[record.id] = record
    end

    @instance = new
  end
end
