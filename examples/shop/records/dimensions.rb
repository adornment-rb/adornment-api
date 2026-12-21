# frozen_string_literal: true

module Shop
  # An item's package size (centimetres) and weight (grams), for shipping quotes.
  Dimensions = Data.define(:width_cm, :height_cm, :depth_cm, :weight_g)
end
