# frozen_string_literal: true

module Shop
  class ImageResponse
    include Adornment::Model[description: "An item's uploaded image: what is known of it, not the file."]

    Field String
    attr_reader :filename

    Field String, examples: ["image/png"]
    attr_reader :content_type

    Field Integer, description: "In bytes"
    attr_reader :size

    Field Optional[String], default: nil, description: "What it shows, for those who cannot see it"
    attr_reader :alt
  end
end
