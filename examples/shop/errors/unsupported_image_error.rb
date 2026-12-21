# frozen_string_literal: true

module Shop
  class UnsupportedImageError < Adornment::API::HTTPError
    status 415

    Field String
    attr_reader :content_type
  end
end
