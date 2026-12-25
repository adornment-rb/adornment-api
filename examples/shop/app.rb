# frozen_string_literal: true

# The shop API: one app, in the layout a real project would have.
#
#   records/        the stored records (Structs and Data)
#   store.rb        the in-memory store (a database in a real app)
#   domain/         domain errors, plain Ruby
#   errors/         the API's errors, mapped from the domain errors (`from`, PaymentErrorHandlers)
#   validators/     the app's own parameter check (NoBlank)
#   schemas/        requests (validated input) and responses (what is sent back), JSON:API resources
#   repositories/   the only code that touches the store
#   services/       the payment provider, the currency converter and Google's token check
#   dependencies/   who is calling (security schemes, CurrentUser, RequireUser, RequireAdmin,
#                   GoogleAccount), the login throttle and read-only mode
#   routes/         the operations
#   shop_app.rb     the app: the routes it mounts, its OpenAPI info, app-wide settings
#
# What /docs says of a model, a field, a response or an error is its `description:`, beside the
# declaration; comments are for who reads the code.
#
# It is an app of its own (Gemfile): run `bundle install` and `bundle exec rackup` here, and open
# http://localhost:9292/docs. Seeded users: ann@example.com (admin) and bob@example.com, both
# with the password "secret". With GOOGLE_CLIENT_ID set, the Authorize button also signs you in at
# Google (dependencies/schemes.rb).
require "securerandom"
require "rack/unreloader"
require "adornment/api"

module Shop
  VERSION = "1.0.0"
  SESSION_KEY = "shop.session"
  # The shop's OAuth client at Google, for "Sign in with Google" (POST /auth/google); without it
  # that sign-in is off. See dependencies/schemes.rb for how to get one.
  GOOGLE_CLIENT_ID = ENV.fetch("GOOGLE_CLIENT_ID", nil)

  # rack-unreloader loads the files; with RACK_ENV=development a changed file is reloaded on the
  # next request.
  LOADER = Rack::Unreloader.new(reload: ENV["RACK_ENV"] == "development", handle_reload_errors: true) do
    Shop.application
  end

  # Requires files through the reloader, each once (LOADER.require alone would load a file again
  # after a sibling required it, and that sibling would keep the old class). A folder's files load
  # alphabetically. Each file defines one constant, named after it (schemas/item_response.rb:
  # Shop::ItemResponse, routes/items.rb: Shop::ItemsRoutes); naming it keeps a file that requires a
  # sibling from owning the sibling's.
  # @param paths [Array<String>] files and folders
  def self.require_files(*paths)
    paths.flat_map { |path| File.directory?(path) ? Dir[File.join(path, "*.rb")] : [path] }.each do |file|
      next if $LOADED_FEATURES.include?(File.realpath(file))

      LOADER.require(file) do |path|
        "Shop::#{File.basename(path, '.rb').split('_').map(&:capitalize).join}#{'Routes' if File.dirname(path).end_with?('/routes')}"
      end
    end
  end

  # For a file that needs others of its folder first: requires them, and reloads the file with them.
  #   Shop.require_siblings(__FILE__, "item_response", "page_meta_response")
  def self.require_siblings(file, *names)
    siblings = names.map { |name| File.join(File.dirname(file), "#{name}.rb") }
    require_files(*siblings)
    siblings.each { |sibling| LOADER.record_dependency(sibling, file) }
  end

  # The layers, in the order they build on each other.
  LAYERS = %w[records store.rb domain errors validators schemas repositories services dependencies routes shop_app.rb]
           .map { |path| File.join(__dir__, path) }.freeze

  # A class body keeps the classes it names (`Output ItemResponse`, `from RecordNotFound`,
  # `Dep[UserRepository]`), so a reloaded file reloads every later layer too, shop_app.rb last:
  # the next request gets an app built from them. Recorded before loading, so files reload in
  # layer order; require_siblings then puts a file's siblings before it.
  LAYERS.each_cons(2) do |layer, later|
    LOADER.record_dependency(layer, later)
    Dir[File.join(layer, "*.rb")].each { |file| LOADER.record_dependency(file, later) } if File.directory?(layer)
  end
  LAYERS.each { |layer| require_files(layer) }

  # The app config.ru serves: built once, and again after a reload replaced ShopApp.
  # @return [ShopApp]
  def self.application
    @application = ShopApp.new unless @application.instance_of?(ShopApp)
    @application
  end

  # A new app, e.g. for tests.
  # @param config [Hash] `App[...]` keys to change (e.g. `strict: false`)
  # @return [ShopApp]
  def self.app(**config) = (config.empty? ? ShopApp : ShopApp[**config]).new
end
