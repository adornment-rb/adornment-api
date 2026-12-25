# frozen_string_literal: true

module Adornment
  module API
    # The Rack application. Configure it with the `App[...]` builder, subclass it and mount
    # endpoints; `new` builds the closed registry (reads every action's and dependency's `Params`,
    # compiles every operation, builds the OpenAPI document) and freezes everything.
    #
    #   class ShopApp < Adornment::API::App[info: { title: "Shop API", version: "1.0.0" },
    #                                      tag_docs: { "Items" => "Everything about items" }]
    #     mount ItemsEndpoint
    #     mount AdminEndpoint, at: "/admin", tags: ["Admin"]
    #   end
    #
    #   run ShopApp.new
    #
    # Subclasses inherit the configuration, mounts and stubs, so a test can replace a dependency
    # without changing the original app class, and `ShopApp[strict: true]`
    # derives a class with some keys changed:
    #
    #   app = Class.new(ShopApp[strict: true]) { stub ItemRepository, FakeRepository.new }.new
    class App
      # The methods the docs pages (see {Runtime::Docs}) answer, sorted as an `Allow` list. Other
      # methods on their paths belong to the app's own routes.
      DOCS_VERBS = %w[GET HEAD].freeze

      # One `mount` of an endpoint class; `at:` replaces its `prefix:`, `tags:` are added to its own.
      Mount = Data.define(:endpoint, :at, :tags)

      @config = DEFAULTS
      @mounts = [].freeze
      @stubs = {}.freeze

      class << self
        # @return [Array<Mount>]
        attr_reader :mounts
        # @return [Hash{Class, Security::Scheme => Object}] stubs by dependency class or scheme
        attr_reader :stubs

        # @return [Config]
        def config = @config || superclass.config

        # A subclass of this app class with some configuration keys set.
        # @return [Class]
        # @raise [ArgumentError] for unknown keys and invalid values
        def [](**config)
          BuilderOptions.check!("App", config, RULES)
          merged = self.config.with(**config.transform_values { |v| Adornment.immutable_copy(v) })
          Class.new(self) { @config = merged }
        end

        # @api private
        def inherited(subclass)
          super
          subclass.instance_variable_set(:@mounts, mounts)
          subclass.instance_variable_set(:@stubs, stubs)
        end

        # Serves the routes of these endpoint classes. `at:` replaces their `prefix:`; `tags:` are
        # added to theirs. Nothing else is overridable.
        # @raise [ArgumentError] for an invalid `at:` or `tags:`
        # @return [void]
        def mount(*endpoints, at: nil, tags: [])
          problem = at && BuilderOptions::PREFIX.call(at)
          raise ArgumentError, "mount at: #{problem}, got #{at.inspect}" if problem

          problem = BuilderOptions::TAGS.call(tags)
          raise ArgumentError, "mount tags: #{problem}, got #{tags.inspect}" if problem

          added = endpoints.flatten.map { |endpoint| Mount.new(endpoint: endpoint, at: at&.dup&.freeze, tags: Adornment.immutable_copy(tags)) }
          @mounts = (@mounts + added).uniq.freeze
          nil
        end

        # Replaces a dependency class (or a security scheme) with a fixed object in apps built from
        # this class, for example in tests. The replaced constructor is never read or called.
        # @param klass [Class, Security::Scheme] used as `Dep[klass]` or `Security[klass]`
        # @raise [ArgumentError] for anything else
        # @return [void]
        def stub(klass, object)
          unless klass.is_a?(Class) || klass.is_a?(Security::Scheme)
            raise ArgumentError, "stub takes a dependency class or a security scheme, got #{klass.inspect}"
          end

          @stubs = stubs.merge(klass => object).freeze
          nil
        end

        # Removes a stub.
        # @return [void]
        def unstub(klass)
          @stubs = stubs.except(klass).freeze
          nil
        end
      end

      # @return [Array<Runtime::Handler>] every operation, compiled
      attr_reader :operations
      # @return [Hash, nil] the OpenAPI document (frozen, string keys); nil with `openapi_url: nil`
      attr_reader :openapi

      # @raise [RegistryError] listing every problem
      def initialize
        config = self.class.config
        @reporter, @operations = compile(config)
        @router = Runtime::Router.new(@operations)
        # The router's errors, rendered once: a request copies only the response Array and the
        # headers (Rack requires both unfrozen).
        @not_found = prerender(NotFound.new)
        @method_not_allowed = (@router.allowed_sets | [DOCS_VERBS]).to_h { |verbs| [verbs, prerender(method_not_allowed(verbs))] }.freeze
        info = config.info_for(self.class)
        shown = @operations.reject { |operation| operation.metadata.hidden }
        @openapi = config.openapi_url && OpenAPI::Generator.new(shown, info: info, servers: config.servers, tag_docs: config.tag_docs,
                                                                       renderer: @reporter.renderer, casing: config.casing_style).document
        @docs = @openapi && Runtime::Docs.routes(@openapi, config, info[:title])
        freeze
      end

      # @param env [Hash]
      # @return [Array] a Rack response
      def call(env)
        verb = env[::Rack::REQUEST_METHOD]
        path = env[::Rack::PATH_INFO] || Runtime::Router::EMPTY
        docs = @docs && @docs[path]
        response = docs && DOCS_VERBS.include?(verb) ? docs.call(env) : route(verb, path, env, docs)
        return response unless verb == "HEAD"

        response[2].close if response[2].respond_to?(:close)
        [response[0], response[1], Outputs::EMPTY_BODY]
      end

      def inspect = "#<#{self.class.name || 'Adornment::API::App'} operations=#{@operations.size}>"

      private

      # Error bodies in the app's casing: each error class's casing compiled now, not on a first error.
      def compile_error_casing(errors, casing, problems)
        return unless casing

        errors.uniq.each do |error|
          ModelAdapter.cased(error, casing) unless error.schema[:fields].empty?
        rescue Model::DefinitionError => e
          problems << "#{error.name || error.inspect}: #{e.message}"
        end
      end

      # Compiles every mounted operation and checks the whole app.
      # @return [Array(Runtime::Reporter, Array<Runtime::Handler>)]
      # @raise [RegistryError] listing every problem
      def compile(config)
        klass = self.class
        problems = []
        registry = Runtime::ErrorRegistry.build(config.error_handlers, problems)
        reporter = Runtime::Reporter.new(strict: config.strict?, registry: registry, renderer: config.renderer)
        compiler = Compiler.new(klass.mounts, stubs: klass.stubs, lint: config.lint?, generate_unique_id: config.generate_unique_id,
                                              dependencies: config.dependencies, reporter: reporter, validators: config.validators,
                                              json_api_negotiation: config.json_api_negotiation, casing: config.casing_style)
        problems.concat(compiler.problems)
        used = Runtime::BUILTIN_ERRORS + compiler.error_classes + registry.handler_errors
        registry.close(used)
        Runtime::ErrorRegistry::Classes.check(used, compiler.error_classes, problems)
        compile_error_casing(used, config.casing_style, problems)
        problems.unshift("#{klass.name || klass.inspect} mounts no endpoints") if klass.mounts.empty?
        problems.concat(Runtime::Docs.reserved_problems(compiler.handlers, config))
        raise RegistryError, problems unless problems.empty?

        [reporter, compiler.handlers]
      end

      # @param docs [#call, nil] the docs page at this path: it adds its methods to the 405's `Allow`
      def route(verb, path, env, docs)
        handler, values = @router.match(verb, path)
        return handler.call(env, values) if handler

        values = values ? (values | DOCS_VERBS).sort : DOCS_VERBS if docs
        status, headers, body = values ? @method_not_allowed[values] : @not_found
        return [status, headers.dup, body] if status

        # several routes match the path, together allowing a list no single one has
        @reporter.render(env, method_not_allowed(values), "#{verb} #{path}")
      end

      def method_not_allowed(verbs) = MethodNotAllowed.new.with_headers("Allow" => verbs.join(", "))

      # @return [Array] a frozen response (status, headers, body) for one of the router's errors
      def prerender(error)
        status, headers, body = @reporter.render({}, error, self.class.name || "App")
        [status, headers.freeze, body.freeze].freeze
      end
    end
  end
end
