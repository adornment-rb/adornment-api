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

        # A strict-mode warning when the document does not list an error for its action: neither
        # declared nor built in, or answered with a status of its own.
        # @param declared [Hash{Class => Outputs::ErrorSpec}] the action's
        def unlisted(env, error, label, declared)
          return unless @strict

          klass = error.class
          reason = if BUILTIN_ERRORS.include?(klass) || declared.key?(klass)
                     return if error.status == klass.status

                     " with the status #{error.status}, which the document does not list: it has #{klass.status}"
                   elsif (parent = declared.each_key.find { |each| klass < each })
                     ", which the document does not list: Raises names its superclass #{parent}"
                   else
                     ", which is not declared in Raises"
                   end
          log(env, "adornment-api: warning: #{label} raised #{klass}#{reason}")
        end

        # An exception answered with a 500.
        def report(env, error, label)
          expose(env, error)
          log(env, "adornment-api: #{label}: #{said(error)}")
        end

        def unhandled(env, error, label)
          raise error if @strict

          expose(env, error)
          log(env, "adornment-api: #{label}: #{said(error)}#{@registry.unused(error.class)}#{trace(error)}")
        end

        # The HTTPError answering an exception that is not one: its registry entry's result, with
        # the exception kept as its origin; an {InternalError} when nothing maps it (strict mode
        # raises the exception), or when the converter fails or gives an undeclared type (strict mode
        # raises). An HTTPError the converter raises is as good as one it returns.
        # @return [HTTPError]
        def convert(env, error, label)
          entry = @registry.resolve(error.class)
          unless entry
            unhandled(env, error, label)
            return InternalError.new
          end

          gave = "returned"
          begin
            result = entry.converter.call(error, env)
          rescue HTTPError => e
            result = e
            gave = "raised"
          end
          unless entry.errors.any? { |type| result.is_a?(type) }
            violation(env, UndeclaredError, "#{entry.location} #{gave} #{result.class}, declared #{entry.errors.map(&:inspect).join(', ')}; " \
                                            "#{label} raised #{said(error)}#{trace(error)}")
            expose(env, error)
            return InternalError.new
          end
          result.__api_origin = error
          if result.status.to_i >= 500 # a server error, logged with where it started
            log(env, "adornment-api: #{label}: #{said(error)} answered with #{result.class} (#{result.status})#{trace(error)}")
          end
          result
        rescue *UNHANDLED => e
          raise if @strict

          expose(env, e)
          log(env, "adornment-api: #{label}: #{entry.location} failed on #{error.class}: #{said(e)}#{trace(error)}")
          InternalError.new
        end

        # The response for an HTTPError: its headers checked against its `Headers`, then the
        # renderer's (with an {ErrorContext} only when the renderer reads one), or no body for a
        # status that never has one; the renderer's 500 when that fails.
        # @param resolver [PointerResolver] the operation's (none for the router's errors)
        # @param header_spec [Outputs::HeaderSpec, nil] the error class's, when the caller has it
        # @return [Array] a Rack response
        def render(env, error, label, resolver = PointerResolver::NONE, header_spec = nil)
          klass = error.class
          raise ResponseValidationError, "#{label} raised #{klass}, which has no status" unless error.status

          spec = header_spec || BUILTIN_HEADER_SPECS[klass] || Outputs::HeaderSpec.new(klass.headers)
          values = error.headers
          if values.empty? && spec.empty? # nothing to check
            headers = Headers.new
          else
            headers = Headers.from(values)
            undeclared = spec.check!(headers, label)
            raise ResponseValidationError, "#{label} raised #{klass} with undeclared header(s) #{undeclared.join(', ')}" unless undeclared.empty?
          end

          return [error.status, headers, Outputs::EMPTY_BODY] if Outputs.bodiless?(error.status)

          @renderer.render(error, headers, (ErrorContext.new(env, resolver) if @renderer.needs_context?(error)))
        rescue *UNHANDLED => e
          report(env, e, "#{label} (#{error.class})")
          @renderer.fallback
        end

        private

        # Where a middleware around the app finds an exception the app answered with a 500 itself:
        # the error trackers read this key after the call.
        def expose(env, error)
          env["rack.exception"] = error
        end

        def trace(error) = "\n  #{Array(error.backtrace).first(5).join("\n  ")}"

        # An exception as one line of the log. Its message may repeat what a client sent: a line
        # break in it would start a line of the client's own, so control characters are written
        # as their escapes (`\n`).
        def said(error)
          "#{error.class}: #{Renderers.utf8(error.message.to_s).gsub(/[\p{Cc}\u2028\u2029]/) { |character| character.dump[1..-2] }}"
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

        # @return [Proc] `call(endpoint_instance, kwargs)`
        def self.for(method_name, keywords)
          unless METHOD.match?(method_name) && keywords.all? { |keyword| KEYWORD.match?(keyword) }
            return -> (target, kwargs) { target.public_send(method_name, **kwargs) }
          end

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
          @body_reader = plan.params.grep(BodyParam).first&.text # there is one at most: several bodies are read by key
          @resolver = PointerResolver.new(plan.params)
          json_api = output.responses.values.grep(Outputs::JSONAPIBody)
          @answers_json_api = json_api_negotiation && !json_api.empty?
          @reads_json_api = json_api_negotiation && plan.params.any? { |param| param.adapter.is_a?(JSONAPI::RequestAdapter) }
          @selector = json_api.find(&:selection) # whose resource graph the request's include/fields are checked against
          freeze
        end

        # @return [String] the full path template, `/items/{id}`
        def path = @template.source

        # @return [Integer] the status of the first `Output`
        attr_reader :default_status

        # @return [#read, nil] what may read the whole body in one step
        # @api private
        attr_reader :body_reader

        # @return [Array<Integer>] every `Output` status
        def statuses = @output.statuses

        # @return [Array<Class>] the errors it answers to JSON:API media types with parameters: a 415 when
        #   it reads or answers JSON:API, a 406 when it answers it
        # @api private
        def negotiation = [(NotAcceptable if @answers_json_api), (UnsupportedMediaType if @answers_json_api || @reads_json_api)].compact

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
          if @answers_json_api || @reads_json_api
            refused = JSONAPI.negotiate(env, answers: @answers_json_api)
            return respond(env, refused) if refused
          end
          selection = select(env) if @selector
          return respond(env, selection) if selection.is_a?(HTTPError)

          ctx = Context.new(env, self) if @contextual
          return around(ctx, env, values, selection) if @plan.around?

          if @takes_arguments
            kwargs = {}
            details = @plan.call(ctx, values, kwargs)
            return respond(env, RequestValidationError.of(details)) unless details.empty?

            value = @invoker.call(@endpoint.new, kwargs)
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

        # The action inside the `Around()` methods of its dependencies. The response is written there too:
        # an output that does not fit is an error for them, and what they raise can still change the answer.
        def around(ctx, env, values, selection)
          response = nil
          done = @plan.around(ctx, values) { |kwargs| response = ctx.close(render(@invoker.call(@endpoint.new, kwargs), ctx, env, selection)) }
        ensure # a body that will not be sent is closed here, as the server closes the others
          response[2].close if response && !done && response[2].respond_to?(:close)
        end

        # The request's JSON:API `include`/`fields`, validated before the action runs. A query
        # string that cannot be parsed is the same 422 the parameters would report.
        # @return [JSONAPI::Selection, nil, HTTPError] a 400 when they do not fit
        def select(env)
          query = Sources.query(env)
          return RequestValidationError.of([Runtime.detail(query.issue, QUERY_LOC)]) if query.instance_of?(Sources::Failure)

          include, fields = JSONAPI.query_selection(query)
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

        def respond(env, error)
          @reporter.unlisted(env, error, @label, @errors)
          @reporter.render(env, error, @label, @resolver, @errors[error.class]&.header_spec)
        end
      end
    end
  end
end
