# frozen_string_literal: true

module Shop
  # An item's uploaded image (its metadata; the bytes are not served by this example).
  class ImageResponse
    include Adornment::Model[]

    Field String
    attr_reader :filename

    Field String
    attr_reader :content_type

    Field Integer
    attr_reader :size

    Field Optional[String], default: nil
    attr_reader :alt
  end
end
