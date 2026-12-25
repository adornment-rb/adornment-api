# frozen_string_literal: true

module Shop
  class DimensionsResponse
    include Adornment::Model[description: "The size and weight of an item's package."]

    Field Float
    attr_reader :width_cm

    Field Float
    attr_reader :height_cm

    Field Float
    attr_reader :depth_cm

    Field Integer
    attr_reader :weight_g
  end
end
