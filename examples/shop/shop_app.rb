# frozen_string_literal: true

module Shop
  class ShopApp < Adornment::API::App[
    info: { title: "Shop API", version: VERSION, description: "A small marketplace: users sell items and order them." },
    tag_docs: { "Auth" => "Signing in and out", "Users" => "Accounts", "Categories" => "How the catalogue is grouped",
                "Items" => "The catalogue", "Catalog" => "The catalogue as JSON:API", "Orders" => "Buying",
                "Preferences" => "Per-browser settings (cookies)", "Admin" => "Running the shop", "System" => "Operations" },
    dependencies: [ReadOnlyMode],           # before every operation
    validators: [NoBlank],                  # checks of the app's own, after the parameters' own
    error_handlers: [PaymentErrorHandlers], # exceptions whose mapping needs logic
    # operationIds for client generators: "items_index", "orders_create", ...
    generate_unique_id: -> (route) { "#{route.tags.last.downcase}_#{route.name}" }
  ]
    mount AuthEndpoint, UsersEndpoint, PreferencesEndpoint, CategoriesEndpoint, ItemsEndpoint, ItemFeedbackEndpoint,
          CatalogEndpoint, OrdersEndpoint, AdminEndpoint
    # One class, two paths: tags are added to the class's, so the operationIds differ.
    mount HealthEndpoint
    mount HealthEndpoint, at: "/livez", tags: ["Kubernetes"]
  end
end
