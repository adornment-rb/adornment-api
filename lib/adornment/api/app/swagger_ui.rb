# frozen_string_literal: true

module Adornment
  module API
    class App
      # Swagger UI's settings as `App[...]` takes them: in snake_case, only the ones Swagger UI
      # has, each with a value of its type. The docs page ({Runtime::Docs}) gives them to Swagger UI
      # under its own names.
      # @api private
      module SwaggerUI
        # `swagger_ui_init_oauth:` key => Swagger UI's name for it and the type of its value
        # ({TYPES}, or the values it may have).
        INIT_OAUTH = {
          client_id: ["clientId", :string],
          client_secret: ["clientSecret", :string],
          realm: ["realm", :string],
          app_name: ["appName", :string],
          scope_separator: ["scopeSeparator", :string],
          scopes: ["scopes", :strings],
          additional_query_string_params: ["additionalQueryStringParams", :params],
          use_basic_authentication_with_access_code_grant: ["useBasicAuthenticationWithAccessCodeGrant", :boolean],
          use_pkce_with_authorization_code_grant: ["usePkceWithAuthorizationCodeGrant", :boolean]
        }.freeze

        # `swagger_ui_parameters:` key => Swagger UI's name for it and the type of its value: the
        # settings of swagger-ui-dist {Runtime::Docs::SWAGGER_UI} that are plain data. Not here are
        # the ones the docs page sets itself (`url`, `dom_id`, `oauth2RedirectUrl`), the ones that are
        # JavaScript (`requestInterceptor`, `plugins`), and `queryConfigEnabled`, which lets a link to
        # the docs page change every other setting.
        PARAMETERS = {
          deep_linking: ["deepLinking", :boolean],
          display_operation_id: ["displayOperationId", :boolean],
          default_models_expand_depth: ["defaultModelsExpandDepth", :integer],
          default_model_expand_depth: ["defaultModelExpandDepth", :integer],
          default_model_rendering: ["defaultModelRendering", %w[example model]],
          display_request_duration: ["displayRequestDuration", :boolean],
          doc_expansion: ["docExpansion", %w[list full none]],
          filter: ["filter", :boolean_or_string],
          max_displayed_tags: ["maxDisplayedTags", :integer],
          operations_sorter: ["operationsSorter", %w[alpha method]],
          tags_sorter: ["tagsSorter", %w[alpha]],
          show_extensions: ["showExtensions", :boolean],
          show_common_extensions: ["showCommonExtensions", :boolean],
          syntax_highlight: ["syntaxHighlight", :syntax_highlight],
          try_it_out_enabled: ["tryItOutEnabled", :boolean],
          request_snippets_enabled: ["requestSnippetsEnabled", :boolean],
          supported_submit_methods: ["supportedSubmitMethods", :strings],
          validator_url: ["validatorUrl", :optional_string],
          with_credentials: ["withCredentials", :boolean],
          persist_authorization: ["persistAuthorization", :boolean]
        }.freeze
        SYNTAX_THEMES = %w[agate arta monokai nord obsidian tomorrow-night idea].freeze

        # The type of a setting => what it is called in a message, and whether a value is one.
        TYPES = {
          string: ["a String", -> (v) { v.is_a?(String) }],
          optional_string: ["a String or nil", -> (v) { v.nil? || v.is_a?(String) }],
          strings: ["an Array of Strings", -> (v) { v.is_a?(Array) && v.all?(String) }],
          params: ["a Hash of name => String", -> (v) { v.is_a?(Hash) && v.all? { |k, s| (k.is_a?(String) || k.is_a?(Symbol)) && s.is_a?(String) } }],
          boolean: ["true or false", -> (v) { [true, false].include?(v) }],
          boolean_or_string: ["true, false or a String", -> (v) { [true, false].include?(v) || v.is_a?(String) }],
          integer: ["an Integer", -> (v) { v.is_a?(Integer) }],
          syntax_highlight: [
            "false, or a Hash of activated: (true or false) and theme: (#{SYNTAX_THEMES.join(', ')})",
            lambda do |v|
              v == false || (v.is_a?(Hash) && (v.keys - %i[activated theme]).empty? &&
                             [true, false, nil].include?(v[:activated]) && (v[:theme].nil? || SYNTAX_THEMES.include?(v[:theme])))
            end
          ]
        }.freeze

        class << self
          # The rule of a Hash of settings: only the table's keys, each with a value of its type.
          # @param what [String] what the Hash holds, for a message
          # @param table [Hash] {INIT_OAUTH} or {PARAMETERS}
          # @return [#call] value => the problem, or nil
          def rule(what, table)
            lambda do |v|
              next if v.nil?
              next "must be a Hash of #{what} (#{table.keys.join(', ')}), or nil" unless v.is_a?(Hash)

              unknown = v.keys - table.keys
              next "takes #{table.keys.map { |k| "#{k}:" }.join(', ')}; not #{unknown.map(&:inspect).join(', ')}" unless unknown.empty?

              key, type = v.keys.map { |k| [k, table.fetch(k).last] }.find { |k, t| !fits?(t, v[k]) }
              "#{key}: must be #{type.is_a?(Array) ? "one of #{type.map(&:inspect).join(', ')}" : TYPES.fetch(type).first}" if key
            end
          end

          # @return [Hash{String => Object}] the settings under Swagger UI's names
          def named(settings, table) = settings.to_h { |key, value| [table.fetch(key).first, value] }

          private

          # A type is a key of {TYPES}, or the values a setting may have.
          def fits?(type, value) = type.is_a?(Array) ? type.include?(value) : TYPES.fetch(type).last.call(value)
        end
      end
    end
  end
end
