# frozen_string_literal: true

module Adornment
  module API
    # The configuration `App[...]` checks and stores (the app itself is in app.rb).
    class App
      INFO_KEYS = %i[title version description summary].freeze

      url = -> (v) { "must be a path starting with /, or nil" unless v.nil? || (v.is_a?(String) && v.match?(%r{\A/.*[^/]\z|\A/\z})) }
      boolean = -> (v) { "must be true or false" unless [true, false].include?(v) }

      # Builder key => how its value is checked (the problem, or nil).
      RULES = {
        info: lambda do |v|
          next if v.is_a?(Hash) && v[:title].is_a?(String) && v[:version].is_a?(String) && (v.keys - INFO_KEYS).empty? &&
                  v.each_value.all? { |text| text.nil? || text.is_a?(String) }

          optional = (INFO_KEYS - %i[title version]).map { |k| "#{k}:" }.join(", ")
          "must be a Hash with title: and version: Strings (and optionally #{optional}, Strings too)"
        end,
        servers: lambda do |v|
          next if v.is_a?(Array) && v.all? do |s|
            s.is_a?(Hash) && s[:url].is_a?(String) && (s[:description].nil? || s[:description].is_a?(String)) && (s.keys - %i[url description]).empty?
          end

          "must be an Array of { url:, description: } Hashes of Strings"
        end,
        tag_docs: lambda do |v|
          "must be a Hash of tag name => description Strings" unless v.is_a?(Hash) && v.all? { |k, d| k.is_a?(String) && d.is_a?(String) }
        end,
        strict: boolean,
        lint: boolean,
        json_api_negotiation: boolean,
        openapi_url: url,
        docs_url: url,
        swagger_ui_oauth2_redirect_url: url,
        swagger_ui_init_oauth: SwaggerUI.rule("Swagger UI's initOAuth settings", SwaggerUI::INIT_OAUTH),
        swagger_ui_parameters: SwaggerUI.rule("Swagger UI settings", SwaggerUI::PARAMETERS),
        dependencies: BuilderOptions::DEPENDENCIES,
        generate_unique_id: -> (v) { "must respond to call(route) (see Adornment::API::RouteInfo)" unless v.respond_to?(:call) },
        validators: lambda do |v|
          "must be an Array of validation plugins responding to compile(parameter)" unless v.is_a?(Array) && v.all? { |p| p.respond_to?(:compile) }
        end,
        error_handlers: lambda do |v|
          unless v.is_a?(Array) && v.all? { |k| k.is_a?(Class) && k.include?(ErrorHandlers) }
            "must be an Array of classes that include Adornment::API::ErrorHandlers"
          end
        end,
        error_renderer: lambda do |v|
          next if Runtime::Renderers::BY_NAME.key?(v) || Runtime::Renderers::INTERFACE.all? { |method| v.respond_to?(method) }

          "must be one of #{Runtime::Renderers::BY_NAME.keys.map(&:inspect).join(', ')}, " \
            "or a renderer (#{Runtime::Renderers::INTERFACE.join(', ')})"
        end,
        casing: -> (v) { Casing.problem(v) }
      }.freeze

      # The configuration given to `App[...]`. `strict:` defaults to RACK_ENV=test; `lint:`
      # (adornment-core's bare-constant lint, which parses the endpoint sources) to `strict`;
      # `generate_unique_id:` to {API.generate_unique_id};
      # `swagger_ui_oauth2_redirect_url:` to "/docs/oauth2-redirect"; `swagger_ui_init_oauth:` (the
      # OAuth2 client Swagger UI signs in as: `client_id:`, `scopes:`,
      # `use_pkce_with_authorization_code_grant:` and Swagger UI's other `initOAuth` settings in
      # snake_case) to none; `swagger_ui_parameters:` (how Swagger UI shows the document and sends
      # requests: `persist_authorization:`, `doc_expansion:`, `with_credentials:` and the others of
      # {SwaggerUI::PARAMETERS}) to none; `dependencies:`
      # (built first, before endpoint and operation dependencies) to none; `validators:`
      # (validation plugins, see {Validation}) to none; `error_handlers:` (the
      # {ErrorHandlers} classes whose `ExceptionHandler`s the app uses) to none; `error_renderer:`
      # (how errors become responses, see {Runtime::Renderers}) to `:default`; `json_api_negotiation:`
      # (answer 415 and 406 to JSON:API media types with parameters, such as `; charset=utf-8`, as
      # JSON:API 1.0 asks; false serves them) to true; `casing:` (the casing of JSON bodies
      # and responses, see {Casing}) to `:declared`.
      Config = Data.define(*RULES.keys) do
        # @return [Boolean] `strict:`, or whether RACK_ENV is "test"
        def strict? = strict.nil? ? ENV["RACK_ENV"] == "test" : strict

        # @return [Boolean] `lint:`, or {#strict?}
        def lint? = lint.nil? ? strict? : lint

        # @return [Hash] `info:`, or a title from the app's class name and version "0.1.0"
        def info_for(app_class) = info || { title: app_class.name&.split("::")&.last || "API", version: "0.1.0" }

        # @return [Hash{String => Object}, nil] `swagger_ui_init_oauth:` under Swagger UI's names
        def init_oauth = swagger_ui_init_oauth && SwaggerUI.named(swagger_ui_init_oauth, SwaggerUI::INIT_OAUTH)

        # @return [Hash{String => Object}] `swagger_ui_parameters:` under Swagger UI's names
        def swagger_ui_settings = SwaggerUI.named(swagger_ui_parameters || {}, SwaggerUI::PARAMETERS)

        # @return [Symbol, nil] the casing `casing:` gives; nil for `:declared`
        def casing_style = Casing.resolve(casing, nil)

        # @return [Object] the renderer `error_renderer:` names (or is)
        def renderer
          found = Runtime::Renderers::BY_NAME.fetch(error_renderer, error_renderer)
          found.respond_to?(:with_casing) ? found.with_casing(casing_style) : found
        end
      end

      DEFAULTS = Config.new(info: nil, servers: nil, tag_docs: {}.freeze, strict: nil, lint: nil, json_api_negotiation: true,
                            openapi_url: "/openapi.json", docs_url: "/docs",
                            swagger_ui_oauth2_redirect_url: "/docs/oauth2-redirect", swagger_ui_init_oauth: nil, swagger_ui_parameters: nil,
                            dependencies: [].freeze,
                            generate_unique_id: API.method(:generate_unique_id), validators: [].freeze,
                            error_handlers: [].freeze, error_renderer: :default, casing: :declared)
    end
  end
end
