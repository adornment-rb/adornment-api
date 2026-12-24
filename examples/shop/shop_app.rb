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
    # /docs: a box that filters the operations by tag, Execute without "Try it out" first, and how long each
    # request took. Not `persist_authorization:`, which would keep Google's client secret in the browser.
    swagger_ui_parameters: { filter: true, try_it_out_enabled: true, display_request_duration: true },
    # The client Swagger UI signs in at Google as, when the shop has one. PKCE: the code Google
    # redirects back with is of no use to anyone who did not start the sign-in.
    swagger_ui_init_oauth: GOOGLE_CLIENT_ID && { client_id: GOOGLE_CLIENT_ID, scopes: Schemes::GOOGLE_SCOPES.keys,
                                                 use_pkce_with_authorization_code_grant: true },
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
