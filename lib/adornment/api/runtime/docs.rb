# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # The pages an app serves besides its operations: the OpenAPI document (`openapi_url:`),
      # Swagger UI (`docs_url:`) and Swagger UI's OAuth2 redirect page
      # (`swagger_ui_oauth2_redirect_url:`). Each answers GET and HEAD, with or without a trailing /.
      # @api private
      module Docs
        HTML_TYPE = "text/html; charset=utf-8"

        # Swagger UI page served at `docs_url:` (assets from jsDelivr).
        DOCS_HTML = <<~HTML
          <!DOCTYPE html>
          <html lang="en">
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>%<title>s</title>
            <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui.css">
          </head>
          <body>
            <div id="swagger-ui"></div>
            <script src="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui-bundle.js"></script>
            <script>window.ui = SwaggerUIBundle(Object.assign(%<options>s, { oauth2RedirectUrl: %<redirect>s }));</script>
          </body>
          </html>
        HTML

        # Swagger UI's OAuth2 redirect page (served at `swagger_ui_oauth2_redirect_url:`), with
        # swagger-ui-dist's own script.
        OAUTH2_REDIRECT_HTML = <<~HTML
          <!doctype html>
          <html lang="en-US">
          <head><title>Swagger UI: OAuth2 Redirect</title></head>
          <body>
            <script src="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/oauth2-redirect.js"></script>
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
              pages[config.docs_url] = docs_page(config.openapi_url, redirect, title)
              pages[redirect] = -> (_env) { [200, { "content-type" => HTML_TYPE }, [OAUTH2_REDIRECT_HTML]] } if redirect
            end
            pages.flat_map { |path, handler| [[path, handler], ["#{path}/", handler]] }.to_h.freeze
          end

          # A GET route on one of the pages' paths is a boot error that names the key to change.
          # @param handlers [Array<Handler>]
          # @param config [App::Config]
          # @return [Array<String>] the problems
          def reserved_problems(handlers, config)
            docs = config.docs_url if config.openapi_url
            reserved = { config.openapi_url => ["the OpenAPI document", :openapi_url],
                         docs => ["the docs page", :docs_url],
                         (config.swagger_ui_oauth2_redirect_url if docs) => ["Swagger UI's OAuth2 redirect page", :swagger_ui_oauth2_redirect_url] }
                       .except(nil)
            handlers.filter_map do |handler|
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

          def docs_page(openapi_url, redirect, title)
            title = ::Rack::Utils.escape_html(title.to_s)
            lambda do |env|
              script = env[::Rack::SCRIPT_NAME]
              options = JSON.generate({ url: "#{script}#{openapi_url}", dom_id: "#swagger-ui" }, script_safe: true)
              # Swagger UI needs an absolute redirect URL on the page's own origin.
              redirect_js = redirect ? "window.location.origin + #{JSON.generate("#{script}#{redirect}", script_safe: true)}" : "undefined"
              html = format(DOCS_HTML, title: title, options: options, redirect: redirect_js)
              [200, { "content-type" => HTML_TYPE }, [html]]
            end
          end
        end
      end
    end
  end
end
