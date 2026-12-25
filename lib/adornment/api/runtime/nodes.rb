# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # One dependency as reached by one declaration on one path through an operation's graph
      # (`Dep[...]`, `Security[...]` or a `dependencies:` entry), compiled when the app is built.
      # What builds it (a stub, a scheme or a class) is decided then, so resolving it looks
      # nothing up.
      #
      # Caching is enabled by default: one instance per request, shared by declarations with
      # the same {#key}. A class that takes `SecurityScopes`, itself or through its
      # dependencies, is keyed by its target and scopes, so each scope set gets its own instance.
      # Keys are interned when the app is built, because the request cache compares identity.
      class Node
        # @return [Class, Security::Scheme]
        attr_reader :target
        # @return [Symbol, nil] the keyword it is passed as; nil for `dependencies:` entries
        attr_reader :name
        # @return [Array<String>] every scope required on the way to it, its own included
        attr_reader :scopes
        # @return [Array<Node>] its own dependencies
        attr_reader :children
        # @return [Object] its per-request cache key
        attr_reader :key
        # @return [Array] documentation key used to deduplicate the OpenAPI security traversal
        attr_reader :doc_key

        def initialize(target:, name:, scopes:, cache:, children:, key:, doc_key:)
          @target = target
          @name = name
          @scopes = scopes
          @cache = cache
          @children = children
          @key = key
          @doc_key = doc_key
          freeze
        end

        # @return [Boolean] whether it is kept in the request cache under {#key}
        def cached? = @cache

        # @return [Object] the value of this dependency for the request
        def resolve(ctx)
          return build(ctx) unless @cache

          cache = ctx.cache
          cache.key?(@key) ? cache[@key] : (cache[@key] = build(ctx))
        end
      end

      # A stubbed class or scheme (`App.stub`): the stub, never built.
      class StubNode < Node
        def initialize(value:, **node)
          @value = value
          super(**node)
        end

        def resolve(_ctx) = @value
      end

      # A security scheme: the credential it extracts (or its 401).
      class SchemeNode < Node
        def build(ctx) = @target.call(ctx.request)
      end

      # A dependency class: `target.new(**resolved)`. Its constructor's request parameters were
      # validated into the context's frame for the class; injected values and its own
      # dependencies are added at build time.
      class ClassNode < Node
        # @param reads [Boolean] whether its constructor reads request parameters
        # @param injected [Array<Array(Symbol, Symbol)>] [name, kind] of `Request`, `Response`, `SecurityScopes`
        def initialize(reads:, injected:, **node)
          @reads = reads
          @injected = injected
          @plain = !reads && injected.empty? && node.fetch(:children).empty?
          scopes = node.fetch(:scopes)
          @security_scopes = scopes.empty? ? NO_SCOPES : Security::SecurityScopes.new(scopes: scopes)
          super(**node)
        end

        def build(ctx)
          return @target.new if @plain

          kwargs = @reads ? ctx.frame(@target) : {}
          @injected.each { |name, kind| kwargs[name] = Runtime.inject(kind, ctx, @security_scopes) }
          @children.each { |child| kwargs[child.name] = child.resolve(ctx) }
          @target.new(**kwargs)
        end
      end

      # A dependency class with an `Around()` method. {Plan} opens it before it builds what comes after
      # it; from then on it resolves to the instance the method runs on.
      class AroundNode < ClassNode
        # @param around [Symbol] the method
        def initialize(around:, **node)
          @around = around
          super(**node)
        end

        def resolve(ctx) = ctx.cache.fetch(@key)

        # Builds the instance and runs the block inside its method.
        # @return [Object] what the block returned; the method's own value is not used
        # @raise [Error] when the method does not yield, yields again, or keeps an exception of the
        #   block to itself: there is no response then
        def open(ctx)
          instance = ctx.cache[@key] = build(ctx)
          yielded = done = false
          value = failure = nil
          instance.__send__(@around) do
            raise Error, "#{label} yielded twice: the action runs once" if yielded

            yielded = true
            value = yield
            done = true
            nil
          rescue Exception => e # rubocop:disable Lint/RescueException -- only noted, for the message below
            failure = e
            raise
          end
          return value if done

          raise Error, "#{label} did not yield: the action did not run" unless yielded

          kept = failure.is_a?(HTTPError) ? failure.class : failure.inspect # an HTTPError may hold what the client sent
          raise Error, "#{label} did not raise again what it rescued: #{kept}", cause: failure
        end

        private

        def label = "#{@target.name || @target.inspect}##{@around}"
      end
    end
  end
end
