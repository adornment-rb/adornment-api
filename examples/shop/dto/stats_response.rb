# frozen_string_literal: true

module Shop
  class StatsResponse
    include Adornment::Model[]

    Field Integer
    attr_reader :users

    Field Integer
    attr_reader :items

    Field Integer
    attr_reader :orders

    # Paid and shipped orders, in USD
    Field Float
    attr_reader :revenue
  end
end
