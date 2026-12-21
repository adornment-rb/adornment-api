# frozen_string_literal: true

module Shop
  class ReviewRepository
    def initialize
      @store = Store.instance
    end

    # @return [Array<Review>] the item's reviews, newest first
    def for(item) = @store.reviews.values.select { |review| review.item_id == item.id }.sort_by { |review| -review.id }

    def create(item:, user:, rating:, text:)
      @store.synchronize do
        id = @store.next_id(:reviews)
        @store.reviews[id] = Review.new(id: id, item_id: item.id, user_id: user.id, rating: rating, text: text,
                                        created_at: Time.now.utc)
      end
    end
  end
end
