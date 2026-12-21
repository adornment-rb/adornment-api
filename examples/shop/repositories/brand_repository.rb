# frozen_string_literal: true

module Shop
  class BrandRepository
    def initialize
      @store = Store.instance
    end

    # @return [Array<Brand>] by name
    def all = @store.brands.values.sort_by(&:name)

    # @raise [RecordNotFound]
    def find!(id) = @store.brands.fetch(id) { raise RecordNotFound.new("brand", id) }
  end
end
