# frozen_string_literal: true

module Adornment
  module API
    class Compiler
      # The dependency graph of an app, read and compiled when the app is built.
      #
      # - `Dep[SomeClass]` is `SomeClass.new(**resolved)`. A constructor with parameters declares
      #   all of them with `Params`, read like an action's (its Ruby defaults are ignored: every
      #   keyword is passed); a constructor without parameters (`Object#initialize` included) is
      #   called with none and needs no `Params`.
      # - `Dep[SCHEME]` / `Security[SCHEME]` is the value a security scheme extracts.
      # - A stub (`App.stub`) replaces a class or scheme everywhere; its constructor is not read.
      # - `Raises` above a dependency's `def initialize` declares what its constructor raises, above its
      #   `Around()` method what that raises.
      # - Problems name the full path: `ItemsEndpoint#show -> ItemRepository -> Store#initialize: ...`.
      #
      # Constructors are read level by level with {Signatures.read} (reflection only).
      class Dependencies
        NONE = Runtime::NONE
        NO_SOLO = {}.compare_by_identity.freeze

        class << self
          # The cache keys reached by exactly one cached node of an operation's roots.
          # @param roots [Array<Runtime::Node>]
          # @return [Hash{Object => true}] compared by identity, as the request cache is
          def solo_keys(roots)
            counts = {}.compare_by_identity
            pending = roots.dup
            until pending.empty?
              node = pending.pop
              counts[node.key] = (counts[node.key] || 0) + 1 if node.cached?
              pending.concat(node.children)
            end
            solo = {}.compare_by_identity
            counts.each { |key, count| solo[key] = true if count == 1 }
            solo.freeze
          end
        end

        # A class reached through `Dep[...]`/`Security[...]`, with its compiled constructor.
        #
        # @!attribute [r] params
        #   @return [Array<Runtime::Param>] constructor parameters read from the request
        # @!attribute [r] errors
        #   @return [Array<Class>] `Raises` above its `def initialize` and its `Around()` method
        # @!attribute [r] injected
        #   @return [Array<Parameters::Injected>] `Request`, `Response` and `SecurityScopes`
        # @!attribute [r] children
        #   @return [Array<Parameters::DependencyRef>] its `Dep[...]`/`Security[...]` parameters
        # @!attribute [r] needs
        #   @return [Array<Class>] the classes its constructor depends on
        # @!attribute [r] around
        #   @return [Symbol, nil] its `Around()` method
        Definition = Data.define(:klass, :params, :errors, :injected, :children, :needs, :around) do
          # @return [Boolean] whether its constructor takes `SecurityScopes`
          def takes_scopes? = injected.any? { |i| i.kind == :security_scopes }
        end

        # @return [Hash{Class => Definition}]
        attr_reader :definitions
        # @return [Hash{Class, Security::Scheme => Object}]
        attr_reader :stubs

        # @param roots [Hash{Class, Security::Scheme => String}] what actions and `dependencies:` name => the first user
        # @param problems [Array<String>] appended to
        # @param validators [Array] validation plugins
        # @param adapters [Adapters] the app's parameter casters
        def initialize(roots, stubs:, problems:, adapters:, validators: NONE)
          @stubs = stubs
          @problems = problems
          @adapters = adapters
          @validators = validators
          @definitions = {}
          @paths = {} # class => the path it was first reached by
          @schemes = roots.keys.grep(Security::Scheme)
          read_all(roots.select { |target, _| target.is_a?(Class) }.transform_values { |label| [label] })
          stubs.each_key do |target|
            next if @paths.key?(target) || @schemes.include?(target)

            problems << "stub #{name(target)}: nothing in the app uses Dep[#{name(target)}]"
          end
          check_cycles
          @keys = {} # [class, scopes] => the one frozen key used for it
          @uses_scopes = {}
          @definitions.each_key { |klass| uses_scopes?(klass, []) }
          @definitions.each do |klass, definition|
            definition.children.each { |ref| check_scopes("#{name(klass)}#initialize", ref.target, ref.scopes) }
          end
        end

        # Scopes are only declared by the framework: it cannot read a token, so something that
        # takes `SecurityScopes` has to compare them. Scopes on a target that will never see them
        # are a problem, because the document would promise a check that no code makes.
        # @param where [String] the declaration's place
        def check_scopes(where, target, scopes)
          return if scopes.empty? || sees_scopes?(target, NONE)

          takes = if target.is_a?(Class) then "neither #{name(target)} nor a dependency it builds takes"
                  else "a security scheme only reads the credential, it does not take"
                  end
          @problems << "#{where}: scopes #{scopes.inspect} on #{name(target)} are checked by nothing: #{takes} SecurityScopes"
        end

        # @return [Array<Class>] the classes reachable from `classes` (stubs excluded: they build nothing)
        def closure(classes)
          seen = []
          stack = classes.dup
          until stack.empty?
            klass = stack.pop
            next if seen.include?(klass) || @stubs.key?(klass) || !@definitions.key?(klass)

            seen << klass
            stack.concat(@definitions[klass].needs)
          end
          seen
        end

        # @return [Boolean] whether every class `classes` reach was read without problems
        def known?(classes)
          (classes + closure(classes).flat_map { |klass| @definitions[klass].needs })
            .all? { |klass| @definitions.key?(klass) || @stubs.key?(klass) }
        end

        # The dependency `target` as reached by one declaration, with its own dependencies.
        # @param solo [Hash{Object => true}] cache keys (by identity) that no other cached node of
        #   the operation shares: resolved once per request anyway, so they skip the request cache
        # @param keep [Boolean] whether a `cache: false` one is kept in the request cache too, under a key of
        #   its own: {Runtime::Plan#around} builds it before what takes it
        # @return [Runtime::Node]
        def node(target, name: nil, parent_scopes: NONE, own_scopes: NONE, cache: true, stack: NONE, solo: NO_SOLO, keep: false)
          scopes = (parent_scopes + own_scopes).uniq.freeze
          stubbed = @stubs.key?(target)
          definition = target.is_a?(Class) && !stubbed && !stack.include?(target) ? @definitions[target] : nil
          children = (definition&.children || NONE).map do |ref|
            node(ref.target, name: ref.name, parent_scopes: scopes, own_scopes: ref.scopes, cache: ref.cache, stack: [*stack, target],
                             solo: solo, keep: keep)
          end.freeze
          own = keep && !cache
          key = own ? Object.new.freeze : key(target, scopes)
          # a scheme a dependency takes is asked for its credential before anything is built, and
          # the request cache is where the dependency finds it
          cache = own || (cache && (!solo.key?(key) || (target.is_a?(Security::Scheme) && !stack.empty?)))
          # The documentation key includes scopes for schemes, scoped declarations, and classes
          # that use scopes directly or through dependencies. This keeps distinct requirements visible.
          scoped = !own_scopes.empty? || target.is_a?(Security::Scheme) || @uses_scopes[target] ||
                   children.any? { |child| child.doc_key[1] }
          common = { target: target, name: name, scopes: scopes, cache: cache, children: children, key: key,
                     doc_key: [target, scoped ? scopes.sort : nil].freeze }
          return Runtime::StubNode.new(value: @stubs[target], **common) if stubbed
          return Runtime::SchemeNode.new(**common) if target.is_a?(Security::Scheme)

          common[:reads] = !definition.nil? && !definition.params.empty?
          common[:injected] = (definition&.injected || NONE).map { |i| [i.name, i.kind].freeze }.freeze
          definition&.around ? Runtime::AroundNode.new(around: definition.around, **common) : Runtime::ClassNode.new(**common)
        end

        private

        def key(target, scopes) = @uses_scopes[target] ? (@keys[[target, scopes.sort]] ||= [target, scopes.sort].freeze) : target

        # Reads constructors breadth first: one {Signatures.read} call per level.
        def read_all(queue)
          until queue.empty?
            batch = queue.reject { |klass, _| @paths.key?(klass) }
            batch.each { |klass, path| @paths[klass] = path }
            batch = batch.reject { |klass, _| @stubs.key?(klass) }
            labels = batch.to_h { |klass, path| [klass, [*path, "#{name(klass)}#initialize"].join(" -> ")] }
            report = Signatures.read(labels.map { |klass, label| [klass, :initialize, label] })
            @problems.concat(report.problems)
            queue = {}
            batch.each do |klass, path|
              around = around_method(klass)
              errors = declared_errors(klass, labels[klass], around)
              parameters = report.parameters[[klass, :initialize]] or next
              compiled = parameters.map { |parameter| Parameters.compile(labels[klass], parameter, klass, @problems, @adapters, @validators) }
              next unless compiled.all?

              definition = define(klass, compiled, errors, around)
              @definitions[klass] = definition
              definition.children.each { |ref| @schemes << ref.target unless ref.target.is_a?(Class) }
              definition.needs.each { |needed| queue[needed] ||= [*path, name(klass)] unless @paths.key?(needed) }
            end
          end
        end

        def define(klass, compiled, errors, around)
          children = compiled.grep(Parameters::DependencyRef).freeze
          Definition.new(klass: klass, params: compiled.grep(Runtime::Param).freeze, errors: errors,
                         injected: compiled.grep(Parameters::Injected).freeze, children: children,
                         needs: children.map(&:target).grep(Class).uniq.freeze, around: around)
        end

        # @return [Symbol, nil] the method of a dependency class with an `Around()`: one at most
        def around_method(klass)
          return unless klass.include?(Deps)

          methods = klass.annotated_with(Around).keys
          @problems << "#{name(klass)}: Around() above #{methods.join(' and ')}: a dependency class has one" if methods.size > 1
          (overridden(klass) - methods).each do |method|
            @problems << "#{name(klass)}##{method} replaces a method with an Around() and has none, so nothing would run it: " \
                         "write Around() above it too"
          end
          methods.first
        end

        # @return [Array<Symbol>] the methods with an `Around()` above them, or above one they override
        def overridden(klass)
          own = klass.ancestors.take_while { |ancestor| ancestor != Object }
          own.flat_map { |ancestor| ancestor.instance_methods(false) + ancestor.private_instance_methods(false) }.uniq
             .select { |method| klass.find_annotation(method, Around) }
        end

        # `Raises` above `def initialize` and the `Around()` method; anywhere else in a dependency class
        # it is a problem.
        def declared_errors(klass, label, around)
          return NONE unless klass.include?(Deps)

          begin
            klass.verify_adornments!
          rescue Adornment::LeftoverAnnotations => e
            @problems << "#{label}: #{e.message}"
          end
          declared = klass.annotated_with(Raises)
          (declared.keys - [:initialize, around]).each do |method|
            @problems << "#{name(klass)}##{method}: Raises in a dependency class goes above def initialize or its Around() method"
          end
          [:initialize, around].flat_map { |method| Raises.errors_of(declared[method]) }
        end

        # Whether the scopes declared on `target` reach a `SecurityScopes`. A stub, or a class that
        # could not be read, may take them: only what is known not to is refused.
        def sees_scopes?(target, stack)
          return false unless target.is_a?(Class)
          return true if @stubs.key?(target) || stack.include?(target)

          definition = @definitions[target] or return true
          definition.takes_scopes? || definition.needs.any? { |needed| sees_scopes?(needed, [*stack, target]) }
        end

        # Whether `klass` takes `SecurityScopes`, itself or through a dependency it builds.
        def uses_scopes?(klass, stack)
          return @uses_scopes[klass] if @uses_scopes.key?(klass)

          definition = @definitions[klass]
          return false if definition.nil? || @stubs.key?(klass) || stack.include?(klass)

          @uses_scopes[klass] = definition.takes_scopes? || definition.needs.any? { |needed| uses_scopes?(needed, [*stack, klass]) }
        end

        def check_cycles
          reported = []
          @paths.each_key do |root|
            cycle = find_cycle(root, [])
            next unless cycle && reported.none? { |known| known.sort_by(&:object_id) == cycle.uniq.sort_by(&:object_id) }

            reported << cycle.uniq
            @problems << "dependency cycle: #{[*@paths[cycle.first], *cycle.map { |k| name(k) }].join(' -> ')}"
          end
        end

        def find_cycle(klass, stack)
          return stack[stack.index(klass)..] + [klass] if stack.include?(klass)
          return nil if @stubs.key?(klass) || !@definitions.key?(klass)

          @definitions[klass].needs.each do |needed|
            found = find_cycle(needed, stack + [klass])
            return found if found
          end
          nil
        end

        def name(target) = target.is_a?(Module) ? target.name || target.inspect : target.inspect
      end
    end
  end
end
