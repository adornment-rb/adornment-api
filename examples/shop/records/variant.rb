# frozen_string_literal: true

module Shop
  # One option of an item (a colour and size), with its own stock. `price`: nil sells at the item's.
  # Data, not a Struct: Struct#size would be the member count.
  Variant = Data.define(:id, :item_id, :color, :size, :stock, :price)
end
