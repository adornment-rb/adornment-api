# frozen_string_literal: true

Shop.require_siblings(__FILE__, "domain_error")

module Shop
  class RecordNotFound < DomainError
    # @return [String] "item", "category", "order" or "user"
    attr_reader :resource

    def initialize(resource, id)
      @resource = resource
      super("#{resource.capitalize} #{id} not found")
    end
  end
end
