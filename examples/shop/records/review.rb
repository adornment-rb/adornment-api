# frozen_string_literal: true

module Shop
  Review = Struct.new(:id, :item_id, :user_id, :rating, :text, :created_at, keyword_init: true)
end
