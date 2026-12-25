# frozen_string_literal: true

RSpec.describe Shop::PreferencesEndpoint do
  describe "PUT /preferences/currency" do
    it "sets the currency cookie, which the item search then uses" do
      put_json "/preferences/currency", { currency: "EUR" }
      expect(status).to eq(204)
      expect(last_response.headers["set-cookie"].downcase).to eq("currency=eur; path=/; max-age=31536000; samesite=lax") # Rack 2: SameSite=Lax
      get "/items/1"
      expect(body["price"]).to eq(24.5) # one item is not converted
      get "/items?q=lamp"
      expect(body["meta"]["currency"]).to eq("EUR")
    end

    it "takes the currencies the converter knows only" do
      put_json "/preferences/currency", { currency: "GBP" }
      expect(errors).to eq([["literal_error", %w[body currency]]])
      put_json "/preferences/currency", {}
      expect(errors).to eq([["missing", %w[body currency]]])
    end
  end
end
