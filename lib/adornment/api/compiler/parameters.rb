# frozen_string_literal: true

module Adornment
  module API
    class Compiler
      # Compiles declared parameters (an action's, or a dependency constructor's `Params`, read by
      # {Signatures.read}) into {Runtime::Param}s, the one representation that both the
      # request runtime and the OpenAPI generator read, and applies the rules that span an
      # operation. Every problem is appended to `problems`; a parameter with problems compiles to nil.
      #
      # Requiredness comes only from the annotation: no `default:` means required (Path is always
      # required). The method's Ruby defaults are never read: the runtime passes every keyword.
      module Parameters
        NONE = Runtime::NONE
        EMPTY_RESERVED = {}.freeze

        # A `Request`, `Response` or `SecurityScopes` parameter.
        Injected = Data.define(:name, :kind)
        # A `Dep[...]` or `Security[...]` parameter.
        DependencyRef = Data.define(:name, :target, :scopes, :cache)

        # Kind of a read parameter => its source and the first element of its `loc` (form fields
        # and files are under "body").
        READ = {
          path: [:path, "path"], query: [:query, "query"], header: [:header, "header"], cookie: [:cookie, "cookie"],
          body: [:body, "body"], form: [:form, "body"], upload: [:form, "body"]
        }.freeze

        # Kind => the type categories it accepts, and the problem for anything else.
        TYPES = {
          path: [%i[scalar], "a scalar type"],
          query: [%i[scalar list model], "a scalar, a list of scalars (List[Integer]) or a model"],
          header: [%i[scalar list model], "a scalar, a list of scalars (List[String]) or a model"],
          cookie: [%i[scalar model], "a scalar or a model"],
          form: [%i[scalar list model], "a scalar, a list of scalars or a model"],
          body: [%i[scalar list model], "a scalar, a list or a model (a Model class, or with the dry integration a contract)"]
        }.freeze

        # Kind => what a field of its model can be. These sources carry text, and only a query has
        # objects (`q[name][like]=a`).
        MODEL_FIELDS = {
          query: "a scalar, a list of scalars, a model or a Map", header: "a scalar or a list of scalars",
          cookie: "a scalar", form: "a scalar or a list of scalars"
        }.freeze

        class << self
          # @param parameter [Signatures::Declared]
          # @param frame [Class, nil] the dependency class, or nil for an action
          # @param adapters [Adapters] the app's parameter casters (shared by equal validations)
          # @param validators [Array] `App[validators:]`
          # @return [Runtime::Param, Injected, DependencyRef, nil] nil when there are problems
          def compile(where, parameter, frame, problems, adapters, validators = NONE)
            annotation = parameter.annotation
            kind = Rules.kind(annotation) # never nil: `Params` refuses anything else when it is declared
            label = "#{where}: #{parameter.name}:"
            before = problems.size
            compiled = case kind
                       when :request, :response, :security_scopes then Injected.new(name: parameter.name, kind: kind)
                       when :dep then dependency(parameter.name, annotation)
                       when :upload then upload(parameter.name, annotation, frame)
                       else typed(label, parameter.name, kind, annotation, frame, problems, [adapters, "#{where} #{parameter.name}"])
                       end
            compiled = with_validators(where, compiled, validators, problems) if compiled.is_a?(Runtime::Param) && !validators.empty?
            compiled && problems.size == before ? compiled : nil
          end

          # `Dep[...]` and `Security[...]`: a dependency class or a security scheme (checked when declared).
          def dependency(name, annotation)
            DependencyRef.new(name: name, target: annotation.type, scopes: annotation.options.fetch(:scopes, NONE),
                              cache: annotation.options.fetch(:cache, true))
          end

          def upload(name, annotation, frame)
            list = Rules.list?(annotation.type)
            key = (annotation.options[:alias] || name.to_s).dup.freeze
            caster = list ? Runtime::UploadListCaster.new(item: Runtime::UploadCaster.new) : Runtime::UploadCaster.new
            param(Runtime::KeyedParam, name, :upload, frame, annotation, key: key, lookup: key, list_lookup: (list ? "#{key}[]".freeze : nil),
                                                                         loc: ["body", key].freeze, caster: caster, list: list)
          end

          # @param shared [Array(Adapters, String)] the app's casters, and this declaration's location
          def typed(label, name, kind, annotation, frame, problems, shared)
            type = annotation.type
            nilable = Rules.optional?(type)
            category = category(kind, Rules.unwrap(type))
            allowed, description = TYPES.fetch(kind)
            unless allowed.include?(category)
              scalars = Rules::SCALARS.map(&:inspect).join(", ")
              problems << "#{label} #{annotation.class.short_name}[T] needs #{description} (scalars: #{scalars}), got #{type.inspect}"
              return nil
            end

            if category == :model
              model(label, name, kind, annotation, frame, nilable, problems, shared.first.casing)
            else
              problems << "#{label} casing: applies to Query models, not to #{type.inspect}" if kind == :query && annotation.options.key?(:casing)
              value(name, kind, annotation, frame, nilable, *shared)
            end
          rescue Model::DefinitionError => e
            problems << "#{label} #{e.message}"
            nil
          end

          # @return [Symbol, nil] :scalar, :list or :model
          def category(kind, type)
            return :scalar if Rules.scalar?(type)

            # Body lists may hold any type adornment-model can validate (Model classes, nested lists).
            return (:list if kind == :body || Rules.scalar?(Rules.unwrap(type.item))) if Rules.list?(type)

            :model if Schema.build(type)
          end

          # A scalar or a list, validated by its own Field (the parameter itself: type, constraints),
          # through the app's adapter for that validation (nil, reported by {Adapters#problems},
          # when it cannot be built).
          def value(name, kind, annotation, frame, nilable, adapters, location)
            casing = Casing.resolve(annotation.options[:casing], adapters.casing) if kind == :body
            caster = adapters.caster(annotation, location, casing) or return nil
            options = annotation.options
            type = Rules.unwrap(annotation.type)
            key = Rules.wire(kind, casing ? Casing.convert(name, casing) : name.to_s, options[:alias]).dup.freeze
            list = Rules.list?(type)
            klass = { path: Runtime::PathParam, body: Runtime::BodyParam, header: Runtime::HeaderParam }.fetch(kind, Runtime::KeyedParam)
            loc = kind == :body ? ["body"] : [READ.fetch(kind)[1], key] # the whole body is the value (embedding adds the key)
            param(klass, name, kind, frame, annotation, key: key, lookup: Rules.lookup(kind, key).dup.freeze,
                                                        list_lookup: (%i[query form].include?(kind) && list ? "#{key}[]".freeze : nil),
                                                        loc: loc.freeze, caster: caster,
                                                        list: list, nilable: nilable)
          end

          # A model: the whole body (or an embedded key), or fields read one by one from a source.
          # @param casing [Symbol, nil] `App[casing:]`
          def model(label, name, kind, annotation, frame, nilable, problems, casing = nil)
            options = annotation.options
            adapter = Schema.build((annotation.document if kind == :body) || Rules.unwrap(annotation.type))
            adapter = adapter.for_input(kind == :body ? :json : :text) if adapter.respond_to?(:for_input)
            return body_model(label, name, annotation, frame, nilable, problems, adapter, casing) if kind == :body

            problems << "#{label} a #{kind.capitalize} model cannot be Optional (its fields are the parameters)" if nilable
            if options.key?(:casing)
              if adapter.respond_to?(:with_casing)
                adapter = adapter.with_casing(Casing.resolve(options[:casing], nil))
              else
                problems << "#{label} casing: applies to Model classes, not to #{annotation.type.inspect}"
              end
            end
            %i[default alias].each do |option|
              next unless options.key?(option)

              problems << "#{label} #{option}: does not apply to a #{kind.capitalize} model " \
                          "(its fields are the parameters; field defaults belong to the model)"
            end
            check_model_fields(label, kind, annotation, adapter, problems) if adapter.instance_of?(ModelAdapter)
            param(Runtime::ModelParam, name, kind, frame, annotation, adapter: adapter, loc: [READ.fetch(kind)[1]].freeze, required: true,
                                                                      default: nil, fields: fields(kind, adapter))
          end

          # A field of a type its source cannot carry is a problem, an optional one too: the document
          # would offer it, and every value of it would be a 422. An adapter of another library decides
          # itself what it makes of text, and so does a class with a `validate` of its own.
          def check_model_fields(label, kind, annotation, adapter, problems)
            return if adapter.own_validate?

            model = adapter.model
            model.schema[:fields].each do |field|
              found = unreadable(kind, field[:type], strict?(model), field[:name].name) or next

              problems << "#{label} #{annotation.class.short_name}[#{annotation.type.inspect}] cannot read its field #{found}: " \
                          "the field of a #{kind.capitalize} model is #{MODEL_FIELDS.fetch(kind)}, " \
                          "and in an AnyOf or a mode: :strict model text is only a String"
            end
          end

          def strict?(model) = model.model_config.mode == :strict

          # @param node [Hash] the IR type node of a model's field
          # @param strict [Boolean] whether the model converts no text
          # @param path [String] the field's name
          # @return [String, nil] the field that a source of this kind cannot fill: this one, or one in it (`filter.size`)
          def unreadable(kind, node, strict, path)
            if kind == :query && [node, *node[:members]].any? { |each| ModelAdapter::NESTED.include?(each[:kind]) }
              return unreadable_in(node, strict, path, {}.compare_by_identity)
            end

            list = node[:kind] == :list
            path unless text?(list ? node[:item] : node, strict) && !(list && kind == :cookie)
          end

          # {#unreadable} for an object of a query, in which objects and lists nest as they do in JSON.
          # @param seen [Hash{Class => String, nil}] what was found in the classes looked at (they may nest each other)
          def unreadable_in(node, strict, path, seen)
            case node[:kind]
            when :dto
              klass = node[:class]
              seen.fetch(klass) do
                seen[klass] = nil
                found = klass.schema[:fields].lazy.filter_map { |field| unreadable_in(field[:type], strict?(klass), "#{path}.#{field[:name]}", seen) }
                seen[klass] = found.first
              end
            when :list then unreadable_in(node[:item], strict, path, seen)
            when :map then text?(node[:key], strict) ? unreadable_in(node[:value], strict, path, seen) : path
            when :any_of then path if node[:members].all? { |member| unreadable_in(member, true, path, seen) }
            else path unless text?(node, strict)
            end
          end

          # @return [Boolean] whether text can be a value of the type. A strict model and the members of an
          #   `AnyOf` convert nothing, so there only a String takes it.
          def text?(node, strict)
            case node[:kind]
            when :string, :any then true
            when :dto, :map, :list then false
            when :any_of then node[:members].any? { |member| text?(member, true) }
            else !strict
            end
          end

          # The whole body (or, embedded, its key named in the style), read in the casing.
          def body_model(label, name, annotation, frame, nilable, problems, adapter, casing)
            options = annotation.options
            style = Casing.resolve(options[:casing], casing)
            if adapter.respond_to?(:with_casing)
              adapter = adapter.with_casing(style)
            elsif options.key?(:casing)
              problems << "#{label} casing: applies to Model classes, not to #{annotation.type.inspect}"
            end
            key = options[:alias] || (style ? Casing.convert(name, style) : name.to_s)
            param(Runtime::BodyParam, name, :body, frame, annotation,
                  adapter: adapter, nilable: nilable, key: key.dup.freeze, loc: ["body"].freeze)
          end

          # @return [Runtime::Param] with every attribute the runtime and OpenAPI read. It keeps a
          #   copy of the supplied options, not the annotation.
          def param(klass, name, kind, frame, annotation, **attributes)
            options = annotation.options.each_with_object({}) { |(key, value), copy| copy[key] = value }.freeze
            has_default = annotation.provided?(:default) && kind != :path
            klass.new(name: name, kind: kind, source: READ.fetch(kind)[0], frame: frame, type: annotation.type, options: options,
                      key: nil, lookup: nil, list_lookup: nil, index: nil, loc: nil, caster: nil, adapter: nil,
                      list: false, nilable: false, validators: NONE, default: has_default ? options[:default] : nil,
                      required: !has_default, embedded: false, fields: nil, claimed: nil, pick: Runtime::PICKS[READ.fetch(kind)[0]],
                      holds_any: holds_any?(attributes[:adapter] || attributes[:caster]),
                      **attributes)
          end

          # Whether an `Any` is somewhere in what a parameter is read with. An adapter of the application's
          # own ({Schema.register}) decides itself what it takes.
          def holds_any?(reader)
            if reader.instance_of?(Caster) then any_in?(reader.adapter.node)
            elsif reader.instance_of?(ModelAdapter) || reader.instance_of?(JSONAPI::RequestAdapter) then any_in?({ kind: :dto, class: reader.model })
            else false
            end
          end

          # @param node [Hash] an IR type node
          # @param seen [Hash{Class => true}] the classes looked at already (they may nest each other)
          def any_in?(node, seen = {}.compare_by_identity)
            Model::IR.nodes(node, members: true).any? do |each|
              next each[:kind] == :any unless (klass = each[:class])
              next false if seen.key?(klass)

              seen[klass] = true
              klass.schema[:fields].any? { |field| any_in?(field[:type], seen) }
            end
          end

          # The fields of a model read field by field (its adapter says which fields are lists).
          def fields(kind, adapter)
            adapter.model_fields.map do |name, list, nested|
              key = Rules.wire(kind, name, nil).dup.freeze
              Runtime::Field.new(name: name, wire: key, lookup: Rules.lookup(kind, key).dup.freeze,
                                 list_lookup: (%i[query form].include?(kind) && list ? "#{key}[]".freeze : nil), list: list,
                                 nested: kind == :query && nested == true)
            end.freeze
          end

          # Compiles the validation plugins for a value parameter.
          def with_validators(where, param, validators, problems)
            return param if param.fields || param.kind == :upload

            type = Rules.unwrap(param.type)
            info = Validation::ParameterInfo.new(name: param.name, kind: param.kind, wire: param.kind == :body ? nil : param.key,
                                                 type: type, nilable: param.nilable, options: param.options,
                                                 owner: param.frame ? "#{param.frame.name || param.frame.inspect}#initialize" : where)
            checks = validators.filter_map { |validator| validator.compile(info) }
            checks.empty? ? param : param.with(validators: checks.freeze)
          rescue Validation::Unsupported => e
            problems << e.message
            nil
          end

          # --- the rules that span an operation's parameters ---------------------------------------

          # Body xor Form/Upload, Body embedding, wire-name collisions, path names against the route
          # template. Each dependency class is in `params` once, however many times it is reached.
          # @param params [Array<Runtime::Param>] the read parameters of the action and its dependencies
          # @param reserved [Hash{Symbol => Runtime::Claimed}] per source, what the operation reads
          #   besides its parameters (security scheme names, a JSON:API selection)
          # @return [Array<Runtime::Param>] with embedding, path indexes and claimed names applied
          def plan(where, params, template, problems, reserved = EMPTY_RESERVED)
            bodies = params.select { |p| p.kind == :body }
            forms = params.select { |p| %i[form upload].include?(p.kind) }
            problems << "#{where}: Body and Form/Upload parameters cannot be combined (a request has one body)" if bodies.any? && forms.any?
            params = embed(params, bodies)
            check_names(where, params, problems)
            params = check_path(where, params, template, problems)
            params.map { |p| p.fields && p.source != :header ? p.with(claimed: claimed(p, params, reserved[p.source])) : p }
          end

          # One Body parameter receives the whole body; several (or `embed: true`) are each read from
          # the key named after the parameter (or its alias). Their names are checked with the others.
          def embed(params, bodies)
            return params unless bodies.size > 1 || bodies.any? { |p| p.options[:embed] }

            params.map do |p|
              next p unless p.kind == :body

              Runtime::KeyedParam.new(**p.to_h, embedded: true, lookup: p.key, loc: ["body", p.key].freeze, pick: Runtime::PICKS.fetch(:body))
            end
          end

          # Wire names must be unique per source across the operation (headers compared by their
          # Rack env key), flattened model fields included. Path names are exempt: a placeholder is
          # one template segment, which the action and its dependencies may all read (the template
          # check matches them).
          def check_names(where, params, problems)
            readers = Hash.new { |h, k| h[k] = [] }
            params.each do |p|
              next if p.kind == :path || (p.kind == :body && !p.embedded)

              owner = p.frame ? "#{p.frame.name || p.frame.inspect}#initialize " : ""
              if p.fields
                p.fields.each { |field| readers[[p.source, field.lookup]] << ["#{owner}#{p.name}: (field #{field.name})", field.wire] }
              else
                readers[[p.source, p.lookup || p.key]] << ["#{owner}#{p.name}:", p.key]
              end
            end
            readers.each do |(source, _key), users|
              next if users.size < 2

              problems << "#{where}: #{users.map(&:first).join(', ')} all read " \
                          "#{source == :body ? 'the body key' : "the #{source} name"} #{users.first[1].inspect}"
            end
          end

          def check_path(where, params, template, problems)
            declared = params.select { |p| p.kind == :path }.map(&:name).uniq
            unless declared.sort == template.param_names.sort
              problems << "#{where}: the route template #{template.source} has {#{template.param_names.join('}, {')}} " \
                          "but the Path parameters are #{declared.map { |n| "#{n}:" }.join(', ').then { |s| s.empty? ? 'none' : s }}"
            end
            check_path_types(where, params, problems)
            params.map { |p| p.kind == :path ? p.with(index: template.param_names.index(p.name)) : p }
          end

          # The action and its dependencies may all read one path segment, and each validates it as
          # it declared it; the document has one parameter for the segment, so they declare one type.
          def check_path_types(where, params, problems)
            params.select { |p| p.kind == :path }.group_by(&:name).each do |name, same|
              schemas = same.map { |p| [p.frame ? "#{p.frame.name || p.frame.inspect}#initialize" : where, p.json_schema] }
              next if schemas.map(&:last).uniq.size < 2

              problems << "#{where}: the Path parameter #{name}: is declared with different types " \
                          "(#{schemas.map { |owner, schema| "#{owner}: #{JSON.generate(schema)}" }.join('; ')}); " \
                          "it is one segment of the path, and the document describes it once: declare it the same way in each"
            end
          end

          # The names a flattened model's adapter must not receive as extra input: those of the other
          # parameters on its source, its own fields' lookups and what else the operation reads there.
          def claimed(param, params, reserved)
            names = params.select { |other| other.source == param.source }.flat_map do |other|
              other.fields ? other.fields.flat_map { |f| [f.lookup, f.list_lookup] } : [other.lookup || other.key, other.list_lookup]
            end
            names.concat(reserved.names) if reserved
            Runtime::Claimed.new(names: names.compact.uniq.freeze, pattern: reserved&.pattern)
          end
        end
      end
    end
  end
end
