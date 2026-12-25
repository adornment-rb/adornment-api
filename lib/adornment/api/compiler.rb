# frozen_string_literal: true

module Adornment
  module API
    # Builds the closed registry: turns mounted endpoint classes into frozen {Runtime::Handler}s
    # and collects every problem, so {App} can raise one {RegistryError}.
    #
    # Stages:
    # 1. collect the routes of every mount (verbs and `Route`, under the mount's `at:` or the
    #    class's `prefix:`) with one reflection call per routed method, and verify each class;
    # 2. read every action's `Params` with {Signatures.read} (reflection only, no source),
    #    then the constructors of the classes named by `Dep[...]`, level by level;
    # 3. compile each operation: parameters, dependency nodes, outputs, errors, operationId;
    # 4. check the app as a whole: lint, duplicate routes and operationIds, security scheme names.
    #
    # Nothing here runs per request, and nothing the compiler builds keeps a reference to it.
    # @api private
    class Compiler
      # One routed method under one mount, before compilation.
      Routed = Data.define(:klass, :name, :verb, :path, :mount, :config, :annotations) do
        def where = "#{klass.name || klass.inspect}##{name}"
      end

      NONE = Runtime::NONE

      string = -> (v) { "must be a String" unless v.nil? || v.is_a?(String) }
      boolean = -> (v) { "must be true or false" unless [true, false, nil].include?(v) } # nil: as false
      # `Operation` keyword => how its value is checked (the problem, or nil).
      METADATA = {
        summary: string, description: string,
        id: -> (v) { "must be a non-empty String" unless v.nil? || (v.is_a?(String) && !v.empty?) },
        tags: BuilderOptions::TAGS, deprecated: boolean, hidden: boolean
      }.freeze

      # @return [Array<Runtime::Handler>]
      attr_reader :handlers
      # @return [Array<String>]
      attr_reader :problems
      # @return [Array<Class>] every HTTPError an operation declares, its route compiled or not
      attr_reader :error_classes

      # @param mounts [Array<App::Mount>]
      # @param stubs [Hash{Class, Security::Scheme => Object}] (see {App.stub})
      # @param generate_unique_id [#call] the operationId of a {RouteInfo} without `Operation id:`
      # @param dependencies [Array] `App[dependencies:]`
      # @param reporter [Runtime::Reporter]
      # @param validators [Array] validation plugins (see {Validation})
      # @param json_api_negotiation [Boolean] `App[json_api_negotiation:]`
      # @param casing [Symbol, nil] `App[casing:]`
      def initialize(mounts, stubs:, lint:, generate_unique_id:, dependencies:, reporter:, validators: NONE, json_api_negotiation: true,
                     casing: nil)
        @problems = []
        @error_classes = []
        @adapters = Adapters.new(casing: casing) # parameters that validate alike share one adapter, in this app only
        @generate_unique_id = generate_unique_id
        @app_dependencies = dependencies
        @reporter = reporter
        @json_api_negotiation = json_api_negotiation
        @validators = validators
        routes = mounts.flat_map { |mount| collect(mount) }
        @verbs = routes.group_by { |route| [route.mount, route.klass, route.name] }.transform_values { |same| same.map(&:verb).uniq }
        @signatures = read_actions(routes)
        @graph = Dependencies.new(roots(routes), stubs: stubs, problems: @problems, adapters: @adapters, validators: validators)
        @handlers = routes.filter_map { |route| compile(route) }.freeze
        lint(mounts.map(&:endpoint).uniq) if lint
        check_duplicates
        check_schemes
        @problems.concat(@adapters.problems)
        @problems.uniq!
      end

      private

      def collect(mount)
        klass = mount.endpoint
        unless klass.is_a?(Class) && klass.include?(Endpoint)
          @problems << "#{klass.inspect} is not an endpoint class (include Adornment::API::Endpoint)"
          return []
        end

        label = klass.name || klass.inspect
        unless klass.instance_method(:initialize).owner.equal?(BasicObject)
          @problems << "#{label} defines initialize; endpoint classes are built by the framework"
        end
        configs = Endpoint.configs(klass)
        @problems << "#{label} includes Endpoint[...] #{configs.size} times; include it once" if configs.size > 1
        verify(klass)

        found = VERB_TYPES.flat_map { |verb, type| klass.annotated_with(type).map { |name, a| [name, verb, a.path] } }
        klass.annotated_with(Route).each do |name, routes|
          routes.each { |route| route.methods.each { |m| found << [name, ROUTE_METHODS.fetch(m), route.path] } }
        end
        @problems << "#{label} declares no routes" if found.empty?
        annotations = {} # one reflection call per method, shared by every route of it
        config = configs.first || EndpointConfig::DEFAULTS
        found.map do |name, verb, path|
          Routed.new(klass: klass, name: name, verb: verb, path: path, mount: mount, config: config,
                     annotations: annotations[name] ||= klass.annotations_for(name))
        end
      end

      def verify(klass)
        klass.verify_adornments!
      rescue Adornment::LeftoverAnnotations => e
        @problems << e.message
      end

      # @return [Hash{Array(Class, Symbol) => Array, nil}] compiled parameters per action; nil
      #   when it has problems (its route is still checked, so every problem is reported)
      def read_actions(routes)
        actions = routes.map { |r| [r.klass, r.name] }.uniq
        report = Signatures.read(actions)
        @problems.concat(report.problems)
        actions.to_h do |klass, name|
          parameters = report.parameters[[klass, name]]
          compiled = parameters&.map do |parameter|
            Parameters.compile("#{klass.name || klass.inspect}##{name}", parameter, nil, @problems, @adapters, @validators)
          end
          [[klass, name], compiled&.all? ? compiled : nil]
        end
      end

      # What actions and `dependencies:` lists name => the first user, for problem paths.
      def roots(routes)
        roots = {}
        @signatures.each do |(klass, name), compiled|
          compiled&.grep(Parameters::DependencyRef)&.each { |ref| roots[ref.target] ||= "#{klass.name || klass.inspect}##{name}" }
        end
        routes.each { |route| entries(route).each { |entry| roots[entry.first] ||= "#{route.where} dependencies:" } }
        roots
      end

      def compile(route)
        where = route.where
        before = @problems.size
        template = parse_template(where, "#{route.mount.at || route.config.prefix}#{route.path}")
        @problems << "#{where}: must be a public method" unless route.klass.public_method_defined?(route.name)
        metadata = route.annotations.grep(Operation).first || Operation.new
        check_metadata(where, metadata)
        compiled = @signatures[[route.klass, route.name]]
        output = Outputs.spec(where, route.annotations, @problems, @adapters.casing)
        plan = template && compiled && plan(where, compiled, template, entries(route), output)
        errors = Outputs.errors(declared_errors(route, plan), @reporter.registry, @problems)
        @error_classes.concat(errors.keys)
        return nil if plan.nil? || @problems.size > before

        tags = (route.config.tags + route.mount.tags + metadata.tags).uniq.freeze
        operation_id = custom_id(route, metadata.id) || generated_id(where, RouteInfo.new(endpoint: route.klass, name: route.name, verb: route.verb,
                                                                                          path: template.source, tags: tags))
        return nil unless operation_id

        Runtime::Handler.new(endpoint: route.klass, method_name: route.name, verb: route.verb, template: template,
                             operation_id: operation_id, metadata: metadata, tags: tags, plan: plan, output: output,
                             errors: errors, reporter: @reporter, json_api_negotiation: @json_api_negotiation)
      end

      # `dependencies:` of the app, endpoint class, and operation, in that order, as
      # [target, scopes]. Invalid entries are reported by {#check_metadata} or the builders.
      def entries(route)
        operation = route.annotations.grep(Operation).first
        listed = operation&.dependencies.is_a?(Array) ? operation.dependencies : NONE
        [*@app_dependencies, *route.config.dependencies, *listed].filter_map do |entry|
          next [entry.dependency, entry.scopes] if entry.is_a?(Security::Requirement)

          [entry, NONE] if Security.entry_problem(entry).nil?
        end
      end

      def check_metadata(where, metadata)
        METADATA.each do |key, rule|
          value = metadata.public_send(key)
          problem = rule.call(value)
          @problems << "#{where}: Operation #{key}: #{problem}, got #{value.inspect}" if problem
        end
        list = metadata.dependencies
        problem = list.is_a?(Array) ? list.filter_map { |entry| Security.entry_problem(entry) }.first : "must be an Array"
        @problems << "#{where}: Operation dependencies: #{problem}" if problem
        extra = metadata.extra
        if !(extra.is_a?(Hash) && extra.keys.all? { |k| k.is_a?(String) || k.is_a?(Symbol) })
          @problems << "#{where}: Operation extra: must be a Hash with String or Symbol keys, got #{extra.inspect}"
        elsif !Model::JSONSchema.json_value?(extra)
          @problems << "#{where}: Operation extra: must hold JSON values (plain data: the document is written from them), got #{extra.inspect}"
        end
      end

      # @return [Runtime::Plan, nil] nil when the action or a dependency has problems (already reported)
      def plan(where, compiled, template, entries, output)
        own = compiled.grep(Parameters::DependencyRef)
        needed = (own.map(&:target) + entries.map(&:first)).grep(Class).uniq
        return nil unless @graph.known?(needed)

        entries.each { |target, scopes| @graph.check_scopes(where, target, scopes) }
        own.each { |ref| @graph.check_scopes(where, ref.target, ref.scopes) }
        dependencies = @graph.closure(needed)
        params = compiled.grep(Runtime::Param) + dependencies.flat_map { |klass| @graph.definitions.fetch(klass).params }
        # with an `Around()` method, each dependency is built in its turn, before what takes it, and found in
        # the request cache; without one, a dependency reached once needs no cache
        around = dependencies.any? { |klass| @graph.definitions.fetch(klass).around }
        build = lambda do |solo|
          entries.map { |target, scopes| @graph.node(target, own_scopes: scopes, solo: solo, keep: around) } +
            own.map { |ref| @graph.node(ref.target, name: ref.name, own_scopes: ref.scopes, cache: ref.cache, solo: solo, keep: around) }
        end
        roots = build.call(Dependencies::NO_SOLO)
        solo = around ? Dependencies::NO_SOLO : Dependencies.solo_keys(roots)
        roots = build.call(solo) unless solo.empty?
        params = Parameters.plan(where, params, template, @problems, reserved(roots, output))
        check_selection(where, params) if selects?(output)
        check_declared_scopes(where, roots)
        Runtime::Plan.new(params: params, injected: compiled.grep(Parameters::Injected).map { |i| [i.name, i.kind].freeze },
                          dependencies: dependencies, roots: roots, multipart: params.any? { |p| p.kind == :upload })
      end

      # Per source, the names the operation reads besides its parameters: those of its query and
      # cookie security schemes, and a JSON:API selection's `include` and `fields[TYPE]`.
      # @return [Hash{Symbol => Runtime::Claimed}]
      def reserved(roots, output)
        names = Hash.new { |h, source| h[source] = [] }
        Security.requirements(roots).map(&:first).each do |scheme|
          source, name = scheme.claims
          names[source] << name if source
        end
        selection = selects?(output)
        names[:query] << "include" if selection
        names.to_h do |source, list|
          [source, Runtime::Claimed.new(names: list.freeze, pattern: source == :query && selection ? JSONAPI::FIELDS_KEY : nil)]
        end
      end

      def selects?(output)
        output ? output.responses.each_value.any? { |body| body.is_a?(API::Outputs::JSONAPIBody) && body.selection } : false
      end

      # `selection: true` reads the query parameters `include` and `fields[TYPE]`. A parameter of the
      # action or of a dependency with one of those names would be read from the same text, and
      # would stand in the document where the selection's parameter is.
      def check_selection(where, params)
        taken = params.select { |param| param.source == :query }.flat_map { |param| param.fields ? param.fields.map(&:wire) : [param.key] }
                      .select { |name| %w[include fields].include?(name) || JSONAPI::FIELDS_KEY.match?(name) }
        return if taken.empty?

        @problems << "#{where}: Output selection: true reads the query parameters include and fields[TYPE]; " \
                     "the Query parameter#{'s' if taken.size > 1} #{taken.map(&:inspect).join(', ')} would be read from the same text: " \
                     "rename #{taken.size > 1 ? 'them' : 'it'} (alias:), or read the selection yourself without selection: true"
      end

      # A scope an operation requires of an OAuth2 scheme is one the scheme's flows declare: the
      # document lists the scopes there are, so a client cannot ask for another. A scheme that
      # declares no scope at all does not list them, and is left alone.
      def check_declared_scopes(where, roots)
        Security.requirements(roots).each do |scheme, scopes|
          flows = scheme.openapi["flows"] or next
          declared = flows.each_value.flat_map { |flow| flow.fetch("scopes", {}).keys }.uniq
          unknown = scopes - declared
          next if declared.empty? || unknown.empty?

          @problems << "#{where}: scopes #{unknown.inspect} are not declared by #{scheme.scheme_name}, " \
                       "whose flows declare #{declared.inspect}: add them to the scheme's scopes:"
        end
      end

      def parse_template(where, path)
        RouteTemplate.parse(path)
      rescue ArgumentError => e
        @problems << "#{where}: #{e.message}"
        nil
      end

      # `Raises` of the action, `raises:` of the class and `Raises` of every dependency it builds.
      def declared_errors(route, plan)
        own = [*Raises.errors_of(route.annotations.grep(Raises).first), *route.config.raises].map { |error| [error, route.where] }
        dependencies = (plan&.dependencies || NONE).flat_map do |klass|
          @graph.definitions.fetch(klass).errors.map { |error| [error, "#{klass.name || klass.inspect}#initialize"] }
        end
        own + dependencies
      end

      # `Operation id:` names one operation. A method routed under several verbs (`Route %i[put
      # patch]`) is one operation for each, so each gets the id with its verb: `save_put`.
      def custom_id(route, id)
        return id if id.nil? || @verbs.fetch([route.mount, route.klass, route.name]).size < 2

        "#{id}_#{route.verb.downcase}"
      end

      def generated_id(where, route)
        id = @generate_unique_id.call(route)
        return id if id.is_a?(String) && !id.empty?

        @problems << "#{where}: generate_unique_id returned #{id.inspect}; it must return a non-empty String"
        nil
      end

      # One lint run for every endpoint class: each source file is parsed once, not once per class.
      def lint(endpoints)
        classes = endpoints.select { |e| e.is_a?(Class) && e.include?(Endpoint) }
        Adornment.lint(*classes).each { |diagnostic| @problems << diagnostic.to_s } unless classes.empty?
      end

      # Checks that every `scheme_name`, as a component key, identifies one definition across all
      # operations.
      # Conflicting definitions are reported as build errors.
      def check_schemes
        schemes = @handlers.flat_map { |handler| Security.requirements(handler.plan.roots).map(&:first) }.uniq
        schemes.group_by { |scheme| OpenAPI.component_key(scheme.scheme_name) }.each do |name, same|
          definitions = same.map(&:openapi).uniq
          next if definitions.size == 1

          @problems << "security scheme name #{name.inspect} has #{definitions.size} different definitions: " \
                       "#{definitions.map { |d| JSON.generate(d) }.join(', ')}; give each its own scheme_name:"
        end
      end

      def check_duplicates
        @handlers.group_by { |handler| [handler.verb, handler.template.key] }.each_value do |same|
          next if same.size < 2

          @problems << "duplicate route #{same.first.verb} #{same.first.template.source}: #{same.map(&:label).join(', ')}"
        end
        @handlers.group_by(&:operation_id).each do |id, same|
          @problems << "duplicate operationId #{id.inspect}: #{same.map(&:label).join(', ')}" if same.size > 1
        end
      end
    end
  end
end
