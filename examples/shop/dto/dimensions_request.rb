# frozen_string_literal: true

module Shop
  # An item's package: a nested object among the attributes of a JSON:API resource (not a
  # resource of its own, so not a relationship).
  class DimensionsRequest
    include Adornment::Model[extra: :forbid]

    Field Float, gt: 0, le: 500
    attr_reader :width_cm

    Field Float, gt: 0, le: 500
    attr_reader :height_cm

    Field Float, gt: 0, le: 500
    attr_reader :depth_cm

    Field Integer, gt: 0, le: 100_000
    attr_reader :weight_g
  end
end
