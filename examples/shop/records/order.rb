# frozen_string_literal: true

module Shop
  Order = Struct.new(:id, :user_id, :lines, :total, :status, :shipping_address, :billing_address, :created_at,
                     keyword_init: true)
end
