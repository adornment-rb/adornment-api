# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # The errors that never need `Raises`: the framework answers with them itself.
      BUILTIN_ERRORS = [RequestValidationError, Security::NotAuthenticated, BadRequest, NotFound, MethodNotAllowed,
                        NotAcceptable, UnsupportedMediaType, InternalError].freeze
      # Their header declarations, built once (no request builds one for a built-in error).
      BUILTIN_HEADER_SPECS = BUILTIN_ERRORS.to_h { |klass| [klass, Outputs::HeaderSpec.new(klass.headers_spec)] }.compare_by_identity.freeze

      # Which {HTTPError} answers an exception that is not one, built when the app is built from
      # every `from` declaration that exists by then and the `ExceptionHandler` methods of the
      # app's `error_handlers:` classes. One entry per exception class; an exception is answered by
      # the entry of its nearest ancestor.
      class ErrorRegistry
        # @!attribute [r] exception
        #   @return [Module] the exception class it answers
        # @!attribute [r] errors
        #   @return [Array<Class>] the HTTPError classes the converter may return
        # @!attribute [r] converter
        #   @return [#call] `(exception, env)` => an HTTPError
        # @!attribute [r] location
        #   @return [String] where it was declared, for messages
        Entry = Data.define(:exception, :errors, :converter, :location)

        # A handler method's arity => its converter.
        INVOKERS = {
          1 => -> (method) { -> (exc, _env) { method.call(exc) } },
          2 => -> (method) { -> (exc, env) { method.call(exc, ::Rack::Request.new(env)) } }
        }.freeze

        class << self
          # @param handler_classes [Array<Class>] `App[error_handlers:]`
          # @param problems [Array<String>] filled with what cannot be registered
          # @return [ErrorRegistry]
          def build(handler_classes, problems)
            mapped = error_classes(HTTPError).select { |klass| current?(klass) }.flat_map(&:mappings)
                                             .filter_map { |mapping| from_entry(mapping, problems) }
            handled = handler_classes.uniq.flat_map { |klass| handler_entries(klass, problems) }
            (mapped + handled).group_by(&:exception).each_value do |same|
              next if same.size == 1

              problems << "#{same.first.exception.inspect} mapped #{same.size} times: #{same.map(&:location).sort.join(', ')}"
            end
            new((mapped + handled).to_h { |entry| [entry.exception, entry] }, handled.flat_map(&:errors).uniq.freeze)
          end

          # @return [Array<Class>] `klass` and every subclass of it that still exists
          def error_classes(klass) = [klass, *klass.subclasses.flat_map { |sub| error_classes(sub) }]

          # Whether `klass` is still the class its name refers to. A code reloader (rack-unreloader,
          # Zeitwerk) removes the constant and defines the class again; the old class lives on in
          # `subclasses` until it is garbage collected, and its `from` would map twice. Classes
          # without a constant name (anonymous, or under an anonymous module) count as current.
          def current?(klass)
            name = klass.name
            return true if name.nil? || name.start_with?("#<")

            Object.const_get(name).equal?(klass)
          rescue NameError
            false
          end

          # Compiles the errors the app answers with (so no request compiles one), and checks them:
          # no field named like an error member or an `Exception` method; and one class per code
          # among the declared ones (built-in errors aside: `NotFoundError` may say "not_found"
          # too). Other error classes are left alone: one that is raised all the same compiles then.
          # @param used [Array<Class>] the built-in errors, the declared ones (with what declared
          #   exceptions map to), and the return types of the app's error handlers
          # @param declared [Array<Class>] the errors its operations declare
          # @param problems [Array<String>]
          def check(used, declared, problems)
            used.uniq.each do |klass|
              label = klass.name || klass.inspect
              begin
                klass.__model_compile!
              rescue Adornment::DefinitionError, Model::DefinitionError => e
                next problems << "#{label}: #{e.message}"
              end

              klass.schema[:fields].each do |field|
                next unless ErrorSettings::RESERVED.include?(field[:name])

                problems << "#{field[:location] || label}: #{label} field #{field[:name]} is reserved " \
                            "(an HTTPError member or an Exception method); rename it"
              end
            end
            (declared.uniq - BUILTIN_ERRORS).group_by(&:code).each do |code, same|
              next unless same.size > 1

              names = same.map { |k| k.name || k.inspect }.join(", ")
              problems << "error code #{code.inspect} is used by #{names}; give each its own code"
            end
          end

          # The error a `from` block's Hash describes: its fields, `source:` and `detail:`.
          # @return [HTTPError]
          def build_error(klass, attributes)
            raise ArgumentError, "the from block must return a Hash of #{klass} field values, got #{attributes.class}" unless attributes.is_a?(Hash)

            error = klass.new(**attributes.except(:source, :detail))
            error.at(*attributes[:source]) if attributes[:source]
            error.with_detail(attributes[:detail]) if attributes[:detail]
            error
          end

          private

          def from_entry(mapping, problems)
            error = mapping.error
            location = "#{error.name || error.inspect} (#{mapping.location})"
            block = mapping.block
            unless block
              names = Model::IR.declared(error).keys # read without compiling the class
              missing = names.reject { |name| mapping.exception.method_defined?(name) }
              unless missing.empty?
                problems << "#{location}: from #{mapping.exception.inspect} without a block reads #{missing.map { |n| "##{n}" }.join(', ')}, " \
                            "which #{mapping.exception.inspect} does not define (pass a block)"
                return nil
              end
              block = -> (exc) { names.to_h { |name| [name, exc.public_send(name)] } }
            end
            Entry.new(exception: mapping.exception, errors: [error].freeze, converter: -> (exc, _env) { build_error(error, block.call(exc)) },
                      location: location)
          rescue Adornment::DefinitionError, Model::DefinitionError => e
            problems << "#{location}: #{e.message}"
            nil
          end

          # The handlers of one `error_handlers:` class (its own and inherited ones), with one
          # instance shared by them.
          def handler_entries(klass, problems)
            label = klass.name || klass.inspect
            handlers = klass.annotated_with(ExceptionHandler)
            if handlers.empty?
              problems << "#{label} is listed in error_handlers: but declares no ExceptionHandler"
              return []
            end
            begin
              instance = klass.new
            rescue StandardError => e
              problems << "#{label}: an error handler class is built with new and no arguments (#{e.class}: #{e.message})"
              return []
            end
            handlers.map do |name, annotation|
              method = instance.method(name)
              Entry.new(exception: annotation.exception, errors: annotation.return_types.freeze,
                        converter: INVOKERS.fetch(method.arity).call(method),
                        location: "#{label}##{name} (#{method.source_location&.join(':')})")
            end
          end
        end

        # @return [Array<Class>] every error the app's handlers may return
        attr_reader :handler_errors

        # @param entries [Hash{Module => Entry}]
        # @param handler_errors [Array<Class>]
        def initialize(entries, handler_errors = [].freeze)
          @entries = entries.compare_by_identity.freeze
          @handler_errors = handler_errors
          freeze
        end

        # @param exception [Module]
        # @return [Entry, nil] the entry of the nearest ancestor (error path only)
        def resolve(exception)
          exception.ancestors.each do |mod|
            entry = @entries[mod]
            return entry if entry
          end
          nil
        end
      end

      # Error renderers: how an {HTTPError} becomes a Rack response. The status is the error's;
      # a renderer owns the body, its content type and the 500 answered when rendering fails.
      #
      # A renderer responds to `render(error, headers, context)` (headers: the error's checked
      # headers, a {Headers}; context: an {ErrorContext} when `needs_context?(error)` says it reads
      # one, else nil; returns `[status, headers, body]`),
      # `content_type`, `fallback` (a 500 response built without the error), and documents what
      # it renders: `openapi_ref(error_class, components)` (a `$ref` to the schema of one error,
      # added to the {OpenAPI::Components}) and `openapi_body(refs)` (the response schema of the
      # errors one status may answer with). The document and the wire come from the same object.
      module Renderers
        # JSON text of an error body. An error repeats the input it rejects, which may hold bytes that are not
        # text: they are written as U+FFFD.
        # @return [String]
        def self.json(body)
          Model::JSONOutput.generate(body)
        rescue ::JSON::GeneratorError
          Model::JSONOutput.generate(scrub(body))
        end

        def self.scrub(value)
          case value
          when ::String then value.valid_encoding? ? value : value.scrub
          when ::Array then value.map { |item| scrub(item) }
          when ::Hash then value.to_h { |key, item| [scrub(key), scrub(item)] }
          else value
          end
        end
        private_class_method :scrub

        # What a renderer object answers. A renderer may also answer `with_casing(casing)` (the
        # same renderer writing the errors' own fields in an `App[casing:]`, {Casing}); the
        # built-in ones do.
        INTERFACE = %i[render needs_context? content_type fallback openapi_ref openapi_body].freeze

        # @param error [HTTPError]
        # @param casing [Symbol, nil]
        # @return [Hash] the error's own fields (Symbol keys), written in the casing
        def self.meta(error, casing)
          return error.meta if casing.nil? || error.class.schema[:fields].empty?

          error.class.cased(casing).to_wire(error).transform_keys(&:to_sym)
        end

        # adornment-api's own format, `application/json`: `{"code", "message"}` plus the error's
        # fields (in the app's casing); `{"detail": [{"loc", "msg", "type", "ctx"}]}` for validation
        # errors and `{"detail": "Not authenticated"}` for a 401.
        class Default
          # Error class => its body; any other error has {STANDARD}'s.
          BODIES = {
            RequestValidationError => lambda do |error|
              { detail: error.details.map do |detail|
                out = { loc: detail.loc, msg: detail.msg, type: detail.type }
                out[:ctx] = detail.ctx if detail.ctx
                out
              end }
            end,
            Security::NotAuthenticated => -> (error) { { detail: error.detail } }
          }.freeze
          STANDARD = lambda do |error, casing = nil|
            body = { code: error.code, message: error.detail }
            meta = Renderers.meta(error, casing)
            meta.empty? ? body : body.merge!(meta)
          end

          # @param casing [Symbol, nil] the casing of the errors' own fields ({Casing})
          def initialize(casing: nil)
            # From the class's settings: no error is built (or model class compiled) while the gem loads.
            @fallback = [JSON.generate(code: InternalError.code, message: InternalError.title).freeze].freeze
            @casing = casing
            freeze
          end

          # @param casing [Symbol, nil]
          # @return [Default] this renderer writing the errors' own fields in `casing`
          def with_casing(casing) = casing == @casing ? self : self.class.new(casing: casing)

          def content_type = JSON_TYPE

          def render(error, headers, _context = nil)
            headers["content-type"] = JSON_TYPE
            [error.status, headers, [Renderers.json(body(error))]]
          end

          # It never shows where an error is: its bodies have no source.
          def needs_context?(_error) = false

          def fallback = [500, { "content-type" => JSON_TYPE }, @fallback]

          # Error class => how its schema is documented (the components it adds, a `$ref`).
          DOCS = {
            RequestValidationError => lambda do |components|
              components.add("ValidationError", OpenAPI::VALIDATION_ERROR)
              components.add("HTTPValidationError", OpenAPI::HTTP_VALIDATION_ERROR)
            end,
            Security::NotAuthenticated => -> (components) { components.add("NotAuthenticated", OpenAPI::NOT_AUTHENTICATED) }
          }.freeze

          # `ErrorOut` for an error without fields; `Error_<code>` with them.
          def openapi_ref(klass, components)
            kind = klass.ancestors.find { |mod| DOCS.key?(mod) }
            return DOCS.fetch(kind).call(components) if kind
            return components.add("ErrorOut", OpenAPI::ERROR_OUT) if klass.schema[:fields].empty?

            fields = components.model_generator(@casing).object(klass, :output)
            components.add("Error_#{klass.code}",
                           { "type" => "object", "title" => fields["title"],
                             "properties" => { "code" => { "const" => klass.code }, "message" => { "type" => "string" } }.merge(fields["properties"]),
                             "required" => ["code", "message", *fields["required"]] })
          end

          def openapi_body(refs) = refs.one? ? refs.first : { "oneOf" => refs }

          INSTANCE = new

          private

          def body(error)
            BODIES.each_pair { |klass, body| return body.call(error) if error.is_a?(klass) }
            STANDARD.call(error, @casing)
          end
        end

        # JSON:API 1.1 error documents, `application/vnd.api+json`: `{"errors": [...]}`, one error
        # object per error (per failed input for a validation error), with `status` (a String),
        # `code`, `title` (the class's), `detail` (left out when it only repeats the title),
        # `source` (only when it points at an input of the request: a `pointer` to a value the
        # request body has, a query `parameter` or a `header`) and `meta` (the error's fields; a
        # validation error's `type`, `input` and `ctx`).
        class JSONAPI
          # Location => how it is shown as a `source` member (none for path parameters and cookies,
          # nor for a failure of the whole query string, which names no parameter).
          SOURCES = {
            body: -> (location, context) { { pointer: JSONAPI.pointer(location.path) } if context.in_body?(location) },
            query: -> (location, _context) { { parameter: location.path.first.to_s } unless location.path.empty? },
            header: -> (location, _context) { { header: location.path.first.to_s } unless location.path.empty? }
          }.freeze

          # @param path [Array<String, Integer>]
          # @return [String] an RFC 6901 JSON Pointer
          def self.pointer(path) = path.map { |segment| "/#{segment.to_s.gsub('~', '~0').gsub('/', '~1')}" }.join

          # @param casing [Symbol, nil] the casing of the errors' own fields (`meta`, {Casing})
          def initialize(casing: nil)
            # From the class's settings: no error is built (or model class compiled) while the gem loads.
            fallback = { status: InternalError.status.to_s, code: InternalError.code, title: InternalError.title }
            @fallback = [JSON.generate(errors: [fallback]).freeze].freeze
            @casing = casing
            freeze
          end

          # @param casing [Symbol, nil]
          # @return [JSONAPI] this renderer writing the errors' own fields in `casing`
          def with_casing(casing) = casing == @casing ? self : self.class.new(casing: casing)

          def content_type = API::JSONAPI::MEDIA_TYPE

          # Only an error with a source, or a validation error (its inputs), is shown with one.
          def needs_context?(error) = !error.source.nil? || error.is_a?(RequestValidationError)

          def render(error, headers, context)
            objects = if error.is_a?(RequestValidationError)
                        error.details.map { |detail| object(error, detail, source(context.detail_location(detail.loc), context)) }
                      else
                        [object(error, nil, context && source(context.location(error.source), context))]
                      end
            headers["content-type"] = content_type
            [error.status, headers, [Renderers.json({ errors: objects })]]
          end

          def fallback = [500, { "content-type" => content_type }, @fallback]

          SOURCE_SCHEMA = { "type" => "object",
                            "properties" => %w[pointer parameter header].to_h { |key| [key, { "type" => "string" }] } }.freeze
          VALIDATION_META = { "type" => "object",
                              "properties" => { "type" => { "type" => "string" }, "input" => {}, "ctx" => { "type" => "object" } },
                              "required" => %w[type] }.freeze

          # `Error_<code>`: one error object, with `code` and `title` as constants and the
          # error's fields as `meta`.
          def openapi_ref(klass, components)
            properties = { "status" => { "type" => "string", "const" => klass.status.to_s }, "code" => { "const" => klass.code },
                           "title" => { "const" => klass.title }, "detail" => { "type" => "string" }, "source" => SOURCE_SCHEMA }
            meta = if klass <= RequestValidationError then VALIDATION_META
                   elsif !klass.schema[:fields].empty? then components.model_generator(@casing).object(klass, :output)
                   end
            properties["meta"] = meta if meta
            components.add("Error_#{klass.code}", { "type" => "object", "title" => klass.name&.split("::")&.last || klass.code,
                                                    "properties" => properties, "required" => ["status", "code", "title", *("meta" if meta)] })
          end

          def openapi_body(refs)
            { "type" => "object", "properties" => { "errors" => { "type" => "array", "items" => refs.one? ? refs.first : { "oneOf" => refs } } },
              "required" => %w[errors] }
          end

          INSTANCE = new

          private

          def source(location, context) = location && SOURCES[location.in]&.call(location, context)

          # One error object; `detail` is one failed input of a validation error.
          def object(error, detail, source)
            text = detail ? detail.msg : error.detail
            meta = detail ? { type: detail.type, input: detail.input, ctx: detail.ctx }.compact : Renderers.meta(error, @casing)
            out = { status: error.status.to_s, code: error.code, title: error.title }
            out[:detail] = text unless text == error.title
            out[:source] = source if source
            out[:meta] = meta unless meta.empty?
            out
          end
        end

        # `App[error_renderer:]` names => renderers.
        BY_NAME = { default: Default::INSTANCE, json_api: JSONAPI::INSTANCE }.freeze
      end
    end
  end
end
