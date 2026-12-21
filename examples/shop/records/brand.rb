# frozen_string_literal: true

module Shop
  # Who makes an item; `country` is an ISO 3166-1 alpha-2 code.
  Brand = Struct.new(:id, :name, :country, keyword_init: true)
end
