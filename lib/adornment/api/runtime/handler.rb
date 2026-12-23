# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # How request-time violations are reported, and how errors become responses. Strict mode
      # (tests) raises; otherwise they are logged to `rack.errors` and answered with a 500 where
      # the response cannot be trusted.
      class Reporter
        # What an action, a dependency or a handler may raise that is answered and logged, not left
        # to the server: also `NotImplementedError`, `LoadError` and a stack overflow, which are
        # not StandardErrors. Signals, `SystemExit` and `NoMemoryError` pass.
        UNHANDLED = [StandardError, ScriptError, SystemStackError].freeze

        # @return [Boolean]
        attr_reader :strict
        # @return [ErrorRegistry]
        attr_reader :registry
        # @return [#render] the app's error renderer (see {Renderers})
        attr_reader :renderer

        def initialize(strict:, registry:, renderer:)
          @strict = strict
          @registry = registry
          @renderer = renderer
          freeze
        end

        def violation(env, error_class, message)
          raise error_class, message if @strict

          log(env, "adornment-api: #{message}")
        end

        # A strict-mode warning; nothing otherwise.
        def warning(env, message)
          log(env, "adornment-api: warning: #{message}") if @strict
        end

        def report(env, error, label)
          log(env, "adornment-api: #{label}: #{said(error)}")
        end

        def unhandled(env, error, label)
          raise error if @strict

          log(env, "adornment-api: #{label}: #{said(error)}#{@registry.unused(error.class)}#{trace(error)}")
        end

        # The HTTPError answering an exception that is not one: its registry entry's result, with
        # the exception kept as its origin; an {InternalError} when nothing maps it (strict mode
        # raises the exception), or when the converter fails or returns an undeclared type
        # (strict mode raises).
        # @return [HTTPError]
        def convert(env, error, label)
          entry = @registry.resolve(error.class)
          unless entry
            unhandled(env, error, label)
            return InternalError.new
          end

          result = entry.converter.call(error, env)
          unless entry.errors.any? { |type| result.is_a?(type) }
            violation(env, UndeclaredError, "#{entry.location} returned #{result.class}, declared #{entry.errors.map(&:inspect).join(', ')}; " \
                                            "#{label} raised #{said(error)}#{trace(error)}")
            return InternalError.new
          end
          result.__api_origin = error
          if result.status.to_i >= 500 # a server error, logged with where it started
            log(env, "adornment-api: #{label}: #{said(error)} answered with #{result.class} (#{result.status})#{trace(error)}")
          end
          result
        rescue *UNHANDLED => e
          raise if @strict

          log(env, "adornment-api: #{label}: #{entry.location} failed on #{error.class}: #{said(e)}#{trace(error)}")
          InternalError.new
        end

        # The response for an HTTPError: its headers checked against its `Headers`, then the
        # renderer's (with an {ErrorContext} only when the renderer reads one); the renderer's 500
        # when that fails.
        # @param resolver [PointerResolver] the operation's (none for the router's errors)
        # @param header_spec [Outputs::HeaderSpec, nil] the error class's, when the caller has it
        # @return [Array] a Rack response
        def render(env, error, label, resolver = PointerResolver::NONE, header_spec = nil)
          klass = error.class
          spec = header_spec || BUILTIN_HEADER_SPECS[klass] || Outputs::HeaderSpec.new(klass.headers_spec)
          values = error.headers
          if values.empty? && spec.empty? # nothing to check
            headers = Headers.new
          else
            headers = Headers.from(values)
            undeclared = spec.check!(headers, label)
            raise ResponseValidationError, "#{label} raised #{klass} with undeclared header(s) #{undeclared.join(', ')}" unless undeclared.empty?
          end

          @renderer.render(error, headers, (ErrorContext.new(env, resolver) if @renderer.needs_context?(error)))
        rescue *UNHANDLED => e
          report(env, e, "#{label} (#{error.class})")
          @renderer.fallback
        end

        private

        def trace(error) = "\n  #{Array(error.backtrace).first(5).join("\n  ")}"

        # An exception as one line of the log. Its message may repeat what a client sent: a line
        # break in it would start a line of the client's own, so control characters are written
        # as their escapes (`\n`).
        def said(error)
          "#{error.class}: #{error.message.to_s.scrub.gsub(/[\p{Cc}\u2028\u2029]/) { |character| character.dump[1..-2] }}"
        end

        def log(env, message)
          (env["rack.errors"] || $stderr).puts(message)
        end
      end

      # How a {Handler} calls its action with the keywords its {Plan} fills: compiled when the app
      # is built into a call that spells each keyword out, so no Hash is copied for `**`. Names
      # that cannot be spelled out (operators, setters) keep `public_send` with `**`.
      module Invoker
        METHOD = /\A[a-z_][A-Za-z0-9_]*[?!]?\z/
        KEYWORD = /\A[a-z_][A-Za-z0-9_]*\z/

        # @return [Proc, nil] `call(endpoint_instance, kwargs)`; nil when the names do not allow it
        def self.for(method_name, keywords)
          return nil unless METHOD.match?(method_name) && keywords.all? { |keyword| KEYWORD.match?(keyword) }

          arguments = keywords.map { |keyword| "#{keyword}: kwargs[:#{keyword}]" }.join(", ")
          module_eval(<<~RUBY, __FILE__, __LINE__ + 1)
            -> (target, kwargs) { target.#{method_name}(#{arguments}) } # -> (target, kwargs) { target.show(id: kwargs[:id], repo: kwargs[:repo]) }
          RUBY
        end
      end

      # One route bound to an endpoint method (an OpenAPI operation), compiled when the app is
      # built. Runs the request: the parameters, dependencies and injected values the action takes
      # ({Plan}), the action, then the declared response. Named Handler because `Operation` is the
      # metadata annotation.
      class Handler
        QUERY_LOC = ["query"].freeze

        # @return [Class] the endpoint class
        attr_reader :endpoint
        # @return [Symbol] the action
        attr_reader :method_name
        # @return [String] the HTTP method ("GET")
        attr_reader :verb
        # @return [RouteTemplate::Template]
        attr_reader :template
        # @return [String]
        attr_reader :operation_id
        # @return [Operation] the `Operation` metadata annotation (defaults when none is declared)
        attr_reader :metadata
        # @return [Array<String>] tags of the class, the mount and the `Operation`
        attr_reader :tags
        # @return [Plan]
        attr_reader :plan
        # @return [Outputs::Spec]
        attr_reader :output
        # @return [Hash{Class => Outputs::ErrorSpec}] every declared error (an exception class
        #   in `Raises` contributes the errors it maps to)
        attr_reader :errors
        # @return [String] "ItemsEndpoint#show"
        attr_reader :label

        # @api private
        def initialize(endpoint:, method_name:, verb:, template:, operation_id:, metadata:, tags:, plan:, output:, errors:, reporter:,
                       json_api_negotiation: true)
          @endpoint = endpoint
          @method_name = method_name
          @verb = verb
          @template = template
          @operation_id = operation_id
          @metadata = metadata
          @tags = tags
          @plan = plan
          @output = output
          @errors = errors.freeze
          @reporter = reporter
          @label = "#{endpoint.name || endpoint.inspect}##{method_name}".freeze
          # decided once, not per request:
          @takes_arguments = !plan.empty?
          @invoker = Invoker.for(method_name, plan.keywords) if @takes_arguments
          @contextual = plan.contextual?
          @reads_form = plan.params.any? { |param| param.source == :form }
          @default_status = output.default_status
          @status_labels = output.statuses.to_h { |status| [status, "#{@label} (#{status})".freeze] }.freeze
          @declared_headers = output.header_specs.to_h { |status, spec| [status, !spec.empty?] }.freeze
          @resolver = PointerResolver.new(plan.params)
          json_api = output.responses.values.grep(Outputs::JSONAPIBody)
          @json_api = json_api_negotiation && !json_api.empty?
          @selector = json_api.find(&:selection) # whose resource graph the request's include/fields are checked against
          freeze
        end

        # @return [String] the full path template, `/items/{id}`
        def path = @template.source

        # @return [Integer] the status of the first `Output`
        attr_reader :default_status

        # @return [Array<Integer>] every `Output` status
        def statuses = @output.statuses

        # @return [Boolean] whether it answers 406 and 415 to JSON:API media types with parameters
        # @api private
        def negotiates? = @json_api

        # @return [Hash{Integer => Object}] the body of each `Output`, by status
        def outputs = @output.responses

        def inspect = "#<Adornment::API::Handler #{@verb} #{@template.source} => #{@label}>"
        alias to_s inspect

        # @api private
        # @param values [Array<String>] raw path segments, in template order
        # @return [Array] a Rack response; multipart tempfiles are released when its body is closed
        def call(env, values)
          return dispatch(env, values) unless @reads_form

          begin
            Sources::Tempfiles.release(env, dispatch(env, values))
          rescue Exception # rubocop:disable Lint/RescueException -- strict mode re-raises; files must not leak
            Sources::Tempfiles.cleanup(env)
            raise
          end
        end

        private

        def dispatch(env, values)
          if @json_api
            refused = JSONAPI.negotiate(env)
            return respond(env, refused) if refused
          end
          selection = select(env) if @selector
          return respond(env, selection) if selection.is_a?(HTTPError)

          ctx = Context.new(env, self) if @contextual
          if @takes_arguments
            kwargs = {}
            details = @plan.call(ctx, values, kwargs)
            return respond(env, RequestValidationError.new(details: details)) unless details.empty?

            value = @invoker ? @invoker.call(@endpoint.new, kwargs) : @endpoint.new.public_send(@method_name, **kwargs)
          else
            value = @endpoint.new.public_send(@method_name)
          end
          render(value, ctx, env, selection)
        rescue HTTPError => e
          respond(env, e)
        rescue ResponseValidationError => e
          @reporter.report(env, e, @label)
          @reporter.renderer.fallback
        rescue *Reporter::UNHANDLED => e
          respond(env, @reporter.convert(env, e, @label))
        end

        # The request's JSON:API `include`/`fields`, validated before the action runs. A query
        # string that cannot be parsed is the same 422 the parameters would report.
        # @return [JSONAPI::Selection, nil, HTTPError] a 400 when they do not fit
        def select(env)
          query = Sources.query(env)
          return RequestValidationError.new(details: [Runtime.detail(query.issue, QUERY_LOC)]) if query.instance_of?(Sources::Failure)

          include, fields = JSONAPI.query_selection(env)
          return nil if include.nil? && fields.nil?

          env[JSONAPI::SELECTION_KEY] = JSONAPI.select(@selector.model, include: include, fields: fields, casing: @selector.casing)
        rescue JSONAPI::InvalidSelection => e
          BadRequest.new.with_detail(e.message)
        end

        def render(value, ctx, env, selection = nil)
          state = ctx&.response_state
          status = state ? state.status : @default_status
          declared = @declared_headers.fetch(status)
          headers = if state then state.headers
                    elsif declared then Headers.new
                    else {}
                    end
          body = @output.responses.fetch(status).write(value, @status_labels.fetch(status), headers, selection)
          check_headers(status, headers, env) if state || declared # raises when a declared header is missing
          [status, headers, body]
        end

        def check_headers(status, headers, env)
          undeclared = @output.header_specs.fetch(status).check!(headers, @label)
          @reporter.violation(env, UndeclaredHeaderError, "#{@label} set undeclared header(s) #{undeclared.join(', ')}") unless undeclared.empty?
        end

        # An error the action may not raise (neither declared, nor a subclass of a declared one, nor
        # built in) is a warning in strict mode; it is answered all the same.
        def respond(env, error)
          klass = error.class
          unless BUILTIN_ERRORS.include?(klass) || @errors.any? { |declared, _| klass <= declared }
            @reporter.warning(env, "#{@label} raised #{klass}, which is not declared in Raises")
          end
          @reporter.render(env, error, @label, @resolver, @errors[klass]&.header_spec)
        end
      end
    end
  end
end
