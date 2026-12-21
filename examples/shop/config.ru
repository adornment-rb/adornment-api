# frozen_string_literal: true

# bundle exec rackup  (in this directory, after bundle install)
#
# rackup sets RACK_ENV=development, so changed files are reloaded on the next request; with
# RACK_ENV=production the app is served directly.
require_relative "app"
require "rack/session/cookie" # Rack 3: gem "rack-session", ">= 2.1.2"; Rack 2: built in

# Set SESSION_SECRET (64+ random bytes, e.g. `ruby -rsecurerandom -e 'puts SecureRandom.hex(64)'`) to keep
# sessions across restarts; without it every start signs with a new random secret.
secret = ENV.fetch("SESSION_SECRET") { SecureRandom.hex(64) }

# Actions reach the session through `request: Request` and `request.session`.
if Rack.release.to_i >= 3
  use Rack::Session::Cookie, key: Shop::SESSION_KEY, same_site: :lax, httponly: true,
                             secrets: secret, serialize_json: true
else
  use Rack::Session::Cookie, key: Shop::SESSION_KEY, same_site: :lax, httponly: true,
                             secret: secret,
                             coder: Rack::Session::Cookie::Base64::JSON.new
end
run(Shop::LOADER.reload? ? Shop::LOADER : Shop.application)
