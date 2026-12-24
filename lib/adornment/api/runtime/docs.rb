# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # The pages an app serves besides its operations: the OpenAPI document (`openapi_url:`),
      # Swagger UI (`docs_url:`, with the settings of `swagger_ui_parameters:`, signing in as the
      # OAuth2 client of `swagger_ui_init_oauth:`) and Swagger UI's OAuth2 redirect page
      # (`swagger_ui_oauth2_redirect_url:`). Each answers GET and HEAD, with or without a trailing /.
      # @api private
      module Docs
        HTML_TYPE = "text/html; charset=utf-8"

        # swagger-ui-dist on jsDelivr, by exact version, and the hash of each file the pages load
        # (Subresource Integrity). The scripts run on the API's own origin: a browser takes them
        # only as they were when this version was pinned.
        SWAGGER_UI = "https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.36.0"
        INTEGRITY = {
          "swagger-ui.css" => "sha256-frn1oSXkvJs/C3GGm2bRo9fFAfly9T1E75HCrmxb2l4=",
          "swagger-ui-bundle.js" => "sha256-sWTFoiU15A2uCMACcWdKZ+Q37BlQmMVfzt+P+sesPIg=",
          "oauth2-redirect.js" => "sha256-pcijTgnklzc4LMUBlEbux8PbNGGWP8W/5Eg2HTxVSek="
        }.freeze
        # @return [String] the attributes that load one of the files
        asset = -> (attribute, file) { %(#{attribute}="#{SWAGGER_UI}/#{file}" integrity="#{INTEGRITY.fetch(file)}" crossorigin="anonymous") }

        # Swagger UI page served at `docs_url:` (assets from jsDelivr).
        DOCS_HTML = <<~HTML.freeze
          <!DOCTYPE html>
          <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>%<title>s</title>
            <link rel="stylesheet" #{asset.call('href', 'swagger-ui.css')}>
          </head>
          <body>
            <div id="swagger-ui"></div>
            <script #{asset.call('src', 'swagger-ui-bundle.js')}></script>
            <script>window.ui = SwaggerUIBundle(Object.assign(%<options>s, { oauth2RedirectUrl: %<redirect>s }));%<init_oauth>s</script>
          </body>
          </html>
        HTML

        # Swagger UI's OAuth2 redirect page (served at `swagger_ui_oauth2_redirect_url:`), with
        # swagger-ui-dist's own script.
        OAUTH2_REDIRECT_HTML = <<~HTML.freeze
          <!doctype html>
          <html lang="en-US">
          <head><title>Swagger UI: OAuth2 Redirect</title></head>
          <body>
            <script #{asset.call('src', 'oauth2-redirect.js')}></script>
          </body>
          </html>
        HTML

        class << self
          # The document is serialized once; under a mount point (SCRIPT_NAME) without configured
          # servers, the mount point is served as its server.
          # @param document [Hash] the OpenAPI document
          # @param config [App::Config] with an `openapi_url`
          # @param title [String] the docs page's title
          # @return [Hash{String => #call}] a Rack handler by path (frozen)
          def routes(document, config, title)
            pages = { config.openapi_url => openapi_page(document, fixed_servers: !config.servers.nil?) }
            if config.docs_url
              redirect = config.swagger_ui_oauth2_redirect_url
              pages[config.docs_url] = docs_page(config, title)
              pages[redirect] = -> (_env) { [200, { "content-type" => HTML_TYPE }, [OAUTH2_REDIRECT_HTML]] } if redirect
            end
            pages.flat_map { |path, handler| [[path, handler], ["#{path}/", handler]] }.to_h.freeze
          end

          # The configuration keys of the pages => what they serve.
          PAGES = { openapi_url: "the OpenAPI document", docs_url: "the docs page",
                    swagger_ui_oauth2_redirect_url: "Swagger UI's OAuth2 redirect page" }.freeze

          # Two pages on one path, or a GET route on a page's path, is a boot error that names the
          # key to change.
          # @param handlers [Array<Handler>]
          # @param config [App::Config]
          # @return [Array<String>] the problems
          def reserved_problems(handlers, config)
            # Each page needs the ones before it: without a document there are no docs.
            served = PAGES.keys.take_while { |key| config.public_send(key) }.group_by { |key| config.public_send(key) }
            clashes = served.filter_map do |path, keys|
              "#{keys.map { |key| "#{key}:" }.join(' and ')} have the same path #{path.inspect}; give each its own" if keys.size > 1
            end
            reserved = served.transform_values { |keys| [PAGES.fetch(keys.first), keys.first] }
            clashes + handlers.filter_map do |handler|
              what, key = reserved[handler.template.source.chomp("/")] if handler.verb == "GET" && handler.template.param_names.empty?
              "#{handler.label}: GET #{handler.template.source} is reserved for #{what}; to serve it, set #{key}: nil or another path" if key
            end
          end

          private

          def openapi_page(document, fixed_servers:)
            json = JSON.generate(document).freeze
            lambda do |env|
              script = env[::Rack::SCRIPT_NAME].to_s
              body = script.empty? || fixed_servers ? json : JSON.generate(document.merge("servers" => [{ "url" => script }]))
              [200, { "content-type" => JSON_TYPE }, [body]]
            end
          end

          def docs_page(config, title)
            title = ::Rack::Utils.escape_html(title.to_s)
            redirect = config.swagger_ui_oauth2_redirect_url
            settings = config.swagger_ui_settings
            # The OAuth2 client Swagger UI signs in as.
            init_oauth = config.init_oauth
            init_oauth &&= " window.ui.initOAuth(#{JSON.generate(init_oauth, script_safe: true)});"
            lambda do |env|
              script = env[::Rack::SCRIPT_NAME]
              # The page's own settings last: no setting of the app replaces them.
              options = JSON.generate({ **settings, "url" => "#{script}#{config.openapi_url}", "dom_id" => "#swagger-ui" }, script_safe: true)
              # Swagger UI needs an absolute redirect URL on the page's own origin.
              redirect_js = redirect ? "window.location.origin + #{JSON.generate("#{script}#{redirect}", script_safe: true)}" : "undefined"
              html = format(DOCS_HTML, title: title, options: options, redirect: redirect_js, init_oauth: init_oauth)
              [200, { "content-type" => HTML_TYPE }, [html]]
            end
          end
        end
      end
    end
  end
end
