# frozen_string_literal: true

module Shop
  # Data, not a Struct: Struct#size would be the member count.
  Image = Data.define(:filename, :content_type, :size, :alt)
end
