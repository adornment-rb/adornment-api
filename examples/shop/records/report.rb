# frozen_string_literal: true

module Shop
  # An item reported as spam, counterfeit, ...: the admins look at them.
  Report = Struct.new(:id, :item_id, :reason, :note, :created_at, keyword_init: true)
end
