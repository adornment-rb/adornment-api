# frozen_string_literal: true

RSpec.describe Shop::ItemFeedbackEndpoint do
  describe "GET /items/{id}/reviews" do
    it "lists an item's reviews, newest first" do
      as_bob
      post_json "/items/1/reviews", { review: { rating: 4, text: "Fine" } }
      post_json "/items/1/reviews", { review: { rating: 5, text: "Bright" } }
      header "X-API-Key", nil
      get "/items/1/reviews"
      expect(body.map { |review| review.values_at("rating", "text", "user_id") }).to eq([[5, "Bright", 2], [4, "Fine", 2]])
      get "/items/2/reviews"
      expect(body).to eq([])
    end

    it "answers 404 for a missing item" do
      get "/items/9/reviews"
      expect(status).to eq(404)
    end
  end

  describe "POST /items/{id}/reviews" do
    before { as_bob }

    it "takes two body parameters, each under its name" do
      post_json "/items/1/reviews", { review: { rating: 5, text: "Bright" }, notify_seller: false }
      expect([status, body.slice("item_id", "user_id", "rating", "text")])
        .to eq([201, { "item_id" => 1, "user_id" => 2, "rating" => 5, "text" => "Bright" }])
    end

    it "defaults the text and notify_seller" do
      post_json "/items/1/reviews", { review: { rating: 3 } }
      expect([status, body["text"]]).to eq([201, ""])
    end

    it "locates failures under each parameter's name" do
      post_json "/items/1/reviews", { rating: 5 }
      expect(errors).to eq([["missing", %w[body review]]])
      post_json "/items/1/reviews", { review: { rating: 6, text: "x" * 2001 }, notify_seller: "maybe" }
      expect(errors).to contain_exactly(["less_than_equal", %w[body review rating]], ["string_too_long", %w[body review text]],
                                        ["bool_parsing", %w[body notify_seller]])
    end

    it "needs a signed-in user and an existing item" do
      post_json "/items/9/reviews", { review: { rating: 5 } }
      expect(status).to eq(404)
      header "X-API-Key", nil
      post_json "/items/1/reviews", { review: { rating: 5 } }
      expect(status).to eq(401)
    end
  end

  describe "POST /items/{id}/reports" do
    it "takes a report from an HTML form, without an account (202)" do
      post "/items/1/reports", reason: "spam", note: "Fake listing"
      expect([status, last_response.body]).to eq([202, ""])
      expect(store.reports.values.map { |report| [report.item_id, report.reason, report.note] }).to eq([[1, "spam", "Fake listing"]])
    end

    it "refuses a blank note (the app's NoBlank validator) and an unknown reason" do
      post "/items/1/reports", reason: "spam", note: "   "
      expect(body["detail"]).to eq([{ "loc" => %w[body note], "msg" => "must not be blank", "type" => "blank" }])
      post "/items/1/reports", reason: "boring"
      expect(errors).to eq([["literal_error", %w[body reason]]])
      expect(store.reports).to be_empty
    end

    it "answers 404 for a missing item" do
      post "/items/9/reports", reason: "spam"
      expect(status).to eq(404)
    end
  end
end
