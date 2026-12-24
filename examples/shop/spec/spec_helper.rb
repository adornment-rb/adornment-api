# frozen_string_literal: true

# The shop's own suite: `bundle exec rspec` in examples/shop. Requests go through config.ru (the
# session cookie included) with rack-test, which keeps cookies between requests like a browser.
# RACK_ENV=test also makes the app strict: a build problem fails at boot.
#
# Seeded (Store#reset! before each example): ann@example.com (1, admin) and bob@example.com (2,
# API key "key-bob", a "home" address), both with the password "secret"; categories Lighting (1)
# and Furniture (2); brands Lumen (1) and Nordic Oak (2); items Desk lamp (1: 24.5, 3 in stock, tags
# desk and led, Lumen) and Oak chair (2: 120.0, 1 in stock, used, Nordic Oak, the lamp as its
# accessory), both Ann's.
#
# Google is replaced by FakeGoogle: the suite asks it nothing. `google_token` makes a token it knows.
ENV["RACK_ENV"] = "test"
ENV["GOOGLE_CLIENT_ID"] = "shop.apps.googleusercontent.com"

require "json"
require "rack/test"
require_relative "../app"

# Stands in for Shop::GoogleTokens: what "Google" answers about a token, by token.
class FakeGoogle
  attr_reader :tokens
  attr_accessor :down

  def initialize = reset!

  def reset!
    @tokens = {}
    @down = false
  end

  def info(token)
    raise Shop::GoogleUnavailable, "execution expired" if down

    tokens[token]
  end
end

module ShopHelpers
  GOOGLE = FakeGoogle.new
  Shop::ShopApp.stub Shop::GoogleTokens, GOOGLE
  APP, = Rack::Builder.parse_file(File.expand_path("../config.ru", __dir__)) # Rack 2 also returns options
  ADDRESS = { line1: "1 Main St", city: "Kyiv", zip: "01001" }.freeze
  ADDRESS_JSON = ADDRESS.transform_keys(&:to_s).freeze

  def app = APP

  def store = Shop::Store.instance

  def status = last_response.status

  def body = JSON.parse(last_response.body)

  # The 422's failures as [type, loc] pairs.
  def errors = body.fetch("detail").map { |detail| detail.values_at("type", "loc") }

  def post_json(path, data) = post(path, JSON.generate(data), "CONTENT_TYPE" => "application/json")

  def put_json(path, data) = put(path, JSON.generate(data), "CONTENT_TYPE" => "application/json")

  def patch_json(path, data) = patch(path, JSON.generate(data), "CONTENT_TYPE" => "application/json")

  # Signs in with the session cookie, which rack-test sends from then on.
  def sign_in(email = "ann@example.com")
    post_json("/auth/login", { email: email, password: "secret" })
    raise "sign-in failed: #{last_response.body}" unless status == 200
  end

  def as_bob = header("X-API-Key", "key-bob")

  def token_for(email = "bob@example.com", scope: nil)
    post("/auth/token", { username: email, password: "secret", scope: scope }.compact)
    body.fetch("access_token")
  end

  def use_token(token) = header("Authorization", "Bearer #{token}")

  # A token Google issued to the shop's client for this account; `about` changes what Google says of it.
  def google_token(email, **about)
    token = "ya29.#{email}"
    GOOGLE.tokens[token] = { "aud" => Shop::GOOGLE_CLIENT_ID, "sub" => "1000", "email" => email, "email_verified" => "true",
                             "scope" => Shop::Schemes::GOOGLE_SCOPES.keys.join(" ") }.merge(about.transform_keys(&:to_s))
    token
  end

  def place_order(lines: [{ item_id: 1 }], payment_method_id: "pm_card_visa", **more)
    post_json("/orders", { lines: lines, shipping_address: ADDRESS, payment_method_id: payment_method_id, **more })
  end
end

RSpec.configure do |config|
  config.include Rack::Test::Methods
  config.include ShopHelpers
  config.before do
    Shop::Store.instance.reset!
    ShopHelpers::GOOGLE.reset!
  end
  config.disable_monkey_patching!
  config.order = :random
  Kernel.srand config.seed

  # Every operation has an example group named after it ("GET /items/{id}"), so a new operation
  # without specs fails the whole-suite run.
  config.after(:suite) do
    whole_suite = config.files_to_run.size == Dir[File.join(__dir__, "**/*_spec.rb")].size &&
                  config.inclusion_filter.rules.empty?
    next unless whole_suite

    described = RSpec.world.example_groups.flat_map(&:descendants).map(&:description)
    operations = Shop.application.operations.map { |operation| "#{operation.verb} #{operation.template.source.chomp('/')}" }
    missing = operations - described
    raise "operations without specs: #{missing.join(', ')}" unless missing.empty?
  end
end
