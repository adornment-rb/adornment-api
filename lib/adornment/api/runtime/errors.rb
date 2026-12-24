# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # The errors that never need `Raises`: the framework answers with them itself.
      BUILTIN_ERRORS = [RequestValidationError, Security::NotAuthenticated, BadRequest, NotFound, MethodNotAllowed,
                        NotAcceptable, UnsupportedMediaType, InternalError].freeze
      # Their header declarations, built once (no request builds one for a built-in error).
      BUILTIN_HEADER_SPECS = BUILTIN_ERRORS.to_h { |klass| [klass, Outputs::HeaderSpec.new(klass.headers)] }.compare_by_identity.freeze

      # Which {HTTPError} answers an exception that is not one, built when the app is built: from
      # the `from` declarations of the error classes the app uses (those its operations and
      # dependencies declare, those its handlers return, and the built-in ones) and from the
      # `ExceptionHandler` methods of its `error_handlers:` classes. An error class the app never
      # names maps nothing for it, and cannot stop it from being built. One entry per exception
      # class; an exception is answered by the entry of its nearest ancestor.
      #
      # It is built in two steps, because `Raises Orders::Declined` names an exception before the
      # app's errors are known: while the operations are compiled, {#declared} finds the mapping of
      # an exception among every `from` there is; {#close} then keeps the mappings of the classes
      # the app turned out to use, and freezes the registry. Requests read {#resolve} only.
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

        # What there is among the error classes of the process: every `from`, and what is wrong with
        # the classes an app uses.
        module Classes
          class << self
            # @return [Hash{Module => Array<ErrorSettings::Mapping>}] every `from` there is, by exception
            def mappings
              error_classes(HTTPError).select { |klass| current?(klass) }.flat_map(&:mappings).group_by(&:exception).compare_by_identity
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
                  problem = field_problem(field) or next
                  problems << "#{field[:location] || label}: #{label} field #{field[:name]} #{problem}"
                end
              end
              (declared.uniq - BUILTIN_ERRORS).group_by(&:code).each do |code, same|
                next unless same.size > 1

                names = same.map { |k| k.name || k.inspect }.join(", ")
                problems << "error code #{code.inspect} is used by #{names}; give each its own code"
              end
            end

            private

            def field_problem(field)
              return "is reserved (an HTTPError member or an Exception method); rename it" if ErrorSettings::RESERVED.include?(field[:name])

              key = Model::IR.step(field)
              "has the key #{key.to_s.inspect}, which is the error's own; give it another" if ErrorSettings::RESERVED_KEYS.include?(key)
            end
          end
        end

        # A handler method's arity => its converter.
        INVOKERS = {
          1 => -> (method) { -> (exc, _env) { method.call(exc) } },
          2 => -> (method) { -> (exc, env) { method.call(exc, ::Rack::Request.new(env)) } }
        }.freeze

        class << self
          # @param handler_classes [Array<Class>] `App[error_handlers:]`
          # @param problems [Array<String>] filled with what cannot be registered, until {#close}
          # @return [ErrorRegistry] open: {#close} it when the app's errors are known
          def build(handler_classes, problems)
            new(handler_classes.uniq.flat_map { |klass| handler_entries(klass, problems) }, problems)
          end

          # @return [Entry, nil] nil when the mapping has a problem (reported)
          def entry(mapping, problems) = from_entry(mapping, problems)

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

          # What `Raises` asks of an error: a status, and headers of known types.
          def check_answer(where, error, problems)
            return problems << "#{where}: ExceptionHandler returns #{error.inspect}, which has no status" unless error.status

            wrong = ErrorSettings.problems(error)
            return problems.concat(wrong.map { |problem| "#{where}: #{problem}" }) unless wrong.empty?

            Compiler::Outputs.header_spec("#{where}: #{error}", error.headers, problems)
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
              annotation.return_types.each { |error| check_answer("#{label}##{name}", error, problems) }
              Entry.new(exception: annotation.exception, errors: annotation.return_types.freeze,
                        converter: INVOKERS.fetch(method.arity).call(method),
                        location: "#{label}##{name} (#{method.source_location&.join(':')})")
            end
          end
        end

        # @return [Array<Class>] every error the app's handlers may return
        attr_reader :handler_errors

        # @param handled [Array<Entry>] the entries of the app's handlers
        # @param problems [Array<String>]
        def initialize(handled, problems = [])
          @handled = handled
          @handler_errors = handled.flat_map(&:errors).uniq.freeze
          @problems = problems
          @known = nil
          @entries = nil
        end

        # While the app is compiled: what answers an exception class that a `Raises` names. Among
        # the handlers and every `from` there is, the nearest ancestor's; two `from` for it are a
        # problem of this app, which names the exception.
        # @param exception [Module]
        # @return [Entry, nil]
        def declared(exception)
          handled = @handled.to_h { |entry| [entry.exception, entry] }.compare_by_identity
          @known ||= Classes.mappings
          exception.ancestors.each do |mod|
            return handled[mod] if handled.key?(mod)

            mappings = @known[mod] or next
            twice(mod, mappings.map { |mapping| location(mapping) }) if mappings.size > 1
            return self.class.entry(mappings.first, @problems)
          end
          nil
        end

        # Keeps the `from` mappings of the error classes the app uses, with its handlers, and
        # freezes the registry.
        # @param used [Array<Class>] the built-in errors, the declared ones and the handlers' return types
        # @return [self]
        def close(used)
          mapped = used.uniq.flat_map(&:mappings).filter_map { |mapping| self.class.entry(mapping, @problems) }
          entries = mapped + @handled
          entries.group_by(&:exception).each_value { |same| twice(same.first.exception, same.map(&:location)) if same.size > 1 }
          @entries = entries.to_h { |entry| [entry.exception, entry] }.compare_by_identity.freeze
          unused = (@known || Classes.mappings).reject { |exception, _| @entries.key?(exception) }
          @unused = unused.transform_values { |mappings| location(mappings.first) }.compare_by_identity.freeze
          @problems = @known = nil
          freeze
        end

        # For the log line of an exception nothing answers: the `from` that would have, on an error
        # class this app does not use.
        # @return [String, nil]
        def unused(exception)
          exception.ancestors.each do |mod|
            return " (#{mod.inspect} is mapped by #{@unused[mod]}, an error no operation of this app declares)" if @unused.key?(mod)
          end
          nil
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

        private

        def location(mapping) = "#{mapping.error.name || mapping.error.inspect} (#{mapping.location})"

        def twice(exception, locations)
          problem = "#{exception.inspect} mapped #{locations.size} times: #{locations.sort.join(', ')}"
          @problems << problem unless @problems.include?(problem)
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
      #
      # {ErrorRenderer} answers all of it for a format that states its body and its schema; the
      # renderers here are such formats.
      module Renderers
        # JSON text of an error body. An error repeats the input it rejects, which may hold what JSON
        # cannot: bytes that are not text are written as U+FFFD, and a number that is not finite
        # (a JSON parser reads `1e400` as infinity) as its name, "Infinity".
        # @return [String]
        def self.json(body)
          Model::JSONOutput.generate(body)
        rescue ::JSON::GeneratorError
          Model::JSONOutput.generate(scrub(body))
        end

        # What an error document repeats of an input it rejects (`meta.input`): a JSON scalar. A
        # String is cut, a number that is not finite is its name, a file is `"<file>"`. An object or
        # a list is not repeated (it is the client's whole body, or holds what the failed field
        # does not: a password next to it), and neither is nil.
        # @return [String, Integer, Float, true, false, nil]
        def self.echo(value)
          case value
          when ::String then value.size > Limits::ECHO ? "#{value[0, Limits::ECHO]}..." : value
          when ::Integer then value if value.bit_length <= Limits::ECHO_BITS
          when ::Float then value.finite? ? value : value.to_s
          when true, false then value
          when ::Hash then FILE if value.key?(:tempfile) # a multipart file part, as Rack reads it
          when UploadFile then FILE
          end
        end
        FILE = "<file>"

        # A String as UTF-8 text: bytes without an encoding are read as UTF-8, another encoding is
        # converted, and what is not text is U+FFFD.
        # @return [String]
        def self.utf8(text)
          text = text.dup.force_encoding(Encoding::UTF_8) if text.encoding == Encoding::BINARY
          text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
        end

        def self.scrub(value)
          case value
          when ::String then utf8(value)
          when ::Float then value.finite? ? value : value.to_s
          when ::Array then value.map { |item| scrub(item) }
          when ::Hash then value.to_h { |key, item| [scrub(key), scrub(item)] }
          else value
          end
        end
        private_class_method :scrub

        # What a renderer object answers. A renderer may also answer `with_casing(casing)` (the
        # same renderer writing the errors' own fields in an `App[casing:]`, {Casing}); an
        # {ErrorRenderer} does.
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
        class Default < ErrorRenderer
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

          # Error class => how its schema is documented (the components it adds, a `$ref`).
          DOCS = {
            RequestValidationError => lambda do |components|
              components.add("ValidationError", OpenAPI::VALIDATION_ERROR)
              components.add("HTTPValidationError", OpenAPI::HTTP_VALIDATION_ERROR)
            end,
            Security::NotAuthenticated => -> (components) { components.add("NotAuthenticated", OpenAPI::NOT_AUTHENTICATED) }
          }.freeze

          # The components of the errors with a body of their own ({DOCS}); `ErrorOut` for an error
          # without fields; `Error_<code>` with them.
          def openapi_ref(error_class, components)
            kind = error_class.ancestors.find { |mod| DOCS.key?(mod) }
            return DOCS.fetch(kind).call(components) if kind
            return components.add("ErrorOut", OpenAPI::ERROR_OUT) if error_class.schema[:fields].empty?

            super
          end

          private

          # It never shows where an error is: its bodies have no source.
          def body(error, _context)
            BODIES.each_pair { |klass, body| return body.call(error) if error.is_a?(klass) }
            STANDARD.call(error, @casing)
          end

          # An error with fields: the class's `code` as a constant, `message`, and the fields next to them.
          def schema(error_class, fields)
            own = { "code" => ErrorSettings.text_schema(error_class, :code), "message" => { "type" => "string" } }
            { "type" => "object", "title" => fields["title"], "properties" => own.merge(fields["properties"]),
              "required" => ["code", "message", *fields["required"]] }
          end

          # From the class's settings: no error is built (or model class compiled) while the gem loads.
          def fallback_body = { code: InternalError.code, message: InternalError.title }
        end

        # JSON:API 1.1 error documents, `application/vnd.api+json`: `{"errors": [...]}`, one error
        # object per error (per failed input for a validation error), with `status` (a String),
        # `code`, `title` (the class's), `detail` (left out when it only repeats the title),
        # `source` (only when it points at an input of the request: a `pointer` to a value the
        # request body has, a query `parameter` or a `header`) and `meta` (the error's fields; a
        # validation error's `type`, `input` and `ctx`; of the input, what {Renderers.echo} repeats).
        class JSONAPI < ErrorRenderer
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

          def content_type = API::JSONAPI::MEDIA_TYPE

          # Only an error with a source, or a validation error (its inputs), is shown with one.
          def needs_context?(error) = !error.source.nil? || error.is_a?(RequestValidationError)

          SOURCE_SCHEMA = { "type" => "object",
                            "properties" => %w[pointer parameter header].to_h { |key| [key, { "type" => "string" }] } }.freeze
          VALIDATION_META = { "type" => "object",
                              "properties" => { "type" => { "type" => "string" }, "input" => { "type" => %w[string number boolean] },
                                                "ctx" => { "type" => "object" } },
                              "required" => %w[type] }.freeze

          private

          def body(error, context)
            objects = if error.is_a?(RequestValidationError)
                        error.details.map { |detail| object(error, detail, source(context.detail_location(detail.loc), context)) }
                      else
                        [object(error, nil, context && source(context.location(error.source), context))]
                      end
            { errors: objects }
          end

          # One error object, with the class's `code` and `title` as constants and the error's fields as `meta`.
          def schema(error_class, fields)
            meta = error_class <= RequestValidationError ? VALIDATION_META : fields
            properties = { "status" => { "type" => "string", "const" => error_class.status.to_s },
                           "code" => ErrorSettings.text_schema(error_class, :code), "title" => ErrorSettings.text_schema(error_class, :title),
                           "detail" => { "type" => "string" }, "source" => SOURCE_SCHEMA }
            properties["meta"] = meta if meta
            { "type" => "object", "title" => error_class.name&.split("::")&.last || error_class.code,
              "properties" => properties, "required" => ["status", "code", "title", *("meta" if meta)] }
          end

          # The document: `errors`, a list of the error objects one status answers with.
          def envelope(error)
            { "type" => "object", "properties" => { "errors" => { "type" => "array", "items" => error } }, "required" => %w[errors] }
          end

          # From the class's settings: no error is built (or model class compiled) while the gem loads.
          def fallback_body = { errors: [{ status: InternalError.status.to_s, code: InternalError.code, title: InternalError.title }] }

          def source(location, context) = location && SOURCES[location.in]&.call(location, context)

          # One error object; `detail` is one failed input of a validation error.
          def object(error, detail, source)
            text = detail ? detail.msg : error.detail
            meta = detail ? validation_meta(detail) : fields(error)
            out = { status: error.status.to_s, code: error.code, title: error.title }
            out[:detail] = text unless text == error.title
            out[:source] = source if source
            out[:meta] = meta unless meta.empty?
            out
          end

          # A failed input's `type`, what is repeated of it (nothing for a missing field: its
          # input is the object it is missing from) and `ctx`.
          def validation_meta(detail)
            meta = { type: detail.type }
            input = Renderers.echo(detail.input) unless detail.type == "missing"
            meta[:input] = input unless input.nil?
            meta[:ctx] = detail.ctx if detail.ctx
            meta
          end
        end

        # Built once the classes are whole: building a renderer calls its `fallback_body`.
        Default::INSTANCE = Default.new
        JSONAPI::INSTANCE = JSONAPI.new

        # `App[error_renderer:]` names => renderers.
        BY_NAME = { default: Default::INSTANCE, json_api: JSONAPI::INSTANCE }.freeze
      end
    end
  end
end
