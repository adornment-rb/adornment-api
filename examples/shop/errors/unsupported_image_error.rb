# frozen_string_literal: true

module Shop
  class UnsupportedImageError < Adornment::API::HTTPError[status: 415, description: "Not a PNG, JPEG or WebP image"]
    Field String, description: "What was sent", examples: ["image/gif"]
    attr_reader :content_type
  end
end
