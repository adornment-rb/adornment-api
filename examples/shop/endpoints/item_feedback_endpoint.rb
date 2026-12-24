# frozen_string_literal: true

module Shop
  # What buyers say about items: reviews (signed in) and reports (anyone). Same prefix and tag as
  # ItemsEndpoint: an endpoint class is a unit of code, not of URL space.
  class ItemFeedbackEndpoint
    include Adornment::API::Endpoint[prefix: "/items", tags: ["Items"]]

    Get "/{id}/reviews"
    Operation summary: "An item's reviews"
    Output [ReviewResponse], description: "All of them, newest first"
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], items: Dep[ItemRepository], reviews: Dep[ReviewRepository]
    def reviews(id:, items:, reviews:) = reviews.for(items.find!(id))

    Post "/{id}/reviews"
    Operation summary: "Review an item"
    Output ReviewResponse, status: 201
    Raises NotFoundError
    # Two body parameters, so each is under its name: {"review": {...}, "notify_seller": true}.
    Params id: Path[Integer, ge: 1], review: Body[CreateReviewRequest],
           notify_seller: Body[Boolean, default: false, description: "Tell the seller of the review"],
           items: Dep[ItemRepository], reviews: Dep[ReviewRepository], current: Dep[RequireUser]
    def review(id:, review:, notify_seller:, items:, reviews:, current:)
      created = reviews.create(item: items.find!(id), user: current.user, rating: review.rating, text: review.text)
      warn "notify the seller of item #{id} about review #{created.id}" if notify_seller # a mailer in a real app
      created
    end

    Post "/{id}/reports"
    Operation summary: "Report an item", description: "Posted by an HTML form (urlencoded); no account needed."
    Output nil, status: 202, description: "Taken: an admin will look at it"
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], reason: Form[String, in: %w[spam counterfeit offensive other]],
           note: Form[String, default: "", max_length: 500, description: "In your own words"],
           items: Dep[ItemRepository], reports: Dep[ReportRepository]
    def report(id:, reason:, note:, items:, reports:)
      reports.create(item: items.find!(id), reason: reason, note: note)
      nil
    end
  end
end
