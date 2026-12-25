# frozen_string_literal: true

module Adornment
  module API
    # Request-time objects: built by the compiler, used by {App#call}; nothing here calls adornment-core.
    module Runtime
      # What an upload's caster returns for a value that is none.
      Refused = Data.define(:issues)

      # An uploaded file (`Upload`): a Rack multipart part becomes an {UploadFile}.
      UploadCaster = Data.define do
        # @return [UploadFile, Refused]
        def call(value, path = NONE)
          return UploadFile.from(value) if value.is_a?(Hash) && value[:tempfile]

          Refused.new(issues: [Schema::Issue.new(type: "value_error", path: path, input: value,
                                                 message: "Value error, Expected UploadFile, received: #{value.class}")])
        end

        # OpenAPI 3.1 schema for binary file content.
        def json_schema(_generator = nil) = { "type" => "string", "contentMediaType" => "application/octet-stream" }
      end

      # `Upload[[UploadFile]]`: every part of the name.
      UploadListCaster = Data.define(:item) do
        # @return [Array<UploadFile>, Refused]
        def call(value)
          files = value.each_with_index.map { |element, index| item.call(element, [index]) }
          refused = files.grep(Refused)
          refused.empty? ? files : Refused.new(issues: refused.flat_map(&:issues))
        end

        def json_schema(_generator = nil) = { "type" => "array", "items" => item.json_schema }
      end

      # One field of a model read from a source (`Query[Model]`): its name, wire name and lookups.
      # A `nested` one is an object in the query string: `q[name][like]=a`.
      Field = Data.define(:name, :wire, :lookup, :list_lookup, :list, :nested) do
        # @return [Boolean] whether `key` of the flat query is a part of it
        def part?(key) = nested && key.start_with?("#{lookup}[")
      end

      # Text sources keep repeated keys as Arrays in wire order; a key without `=` (`?flag`) is "".
      text = -> (value) { value.nil? ? "" : value }
      many = lambda do |data, field|
        one = data.fetch(field.lookup, MISSING)
        bracketed = data.fetch(field.list_lookup, MISSING) # `ids[]=` (Rack's convention)
        next MISSING if one.equal?(MISSING) && bracketed.equal?(MISSING)

        values = []
        [one, bracketed].each do |found|
          next if found.equal?(MISSING)

          found.is_a?(Array) ? found.each { |v| values << text.call(v) } : values << text.call(found)
        end
        values
      end
      last = lambda do |data, field|
        value = data.fetch(field.lookup, MISSING)
        if value.is_a?(Array) then text.call(value.last)
        elsif value.equal?(MISSING) then value
        else text.call(value)
        end
      end

      # How a keyed source yields one value (a parameter, or a model's field): source kind =>
      # `call(data, field)`, returning the raw value or {MISSING}. Lists get every value in wire
      # order; scalars get the last one.
      keyed = -> (data, field) { field.list ? many.call(data, field) : last.call(data, field) }
      PICKS = {
        query: keyed,
        form: keyed,
        header: lambda do |env, field|
          value = env.fetch(field.lookup, MISSING)
          next value if value.equal?(MISSING)

          value = Sources.text(value) # a server passes header values as bytes
          next value unless field.list

          # Bytes that are not text cannot be split: they stay one item, which its type refuses.
          value.valid_encoding? ? value.split(",").map(&:strip) : [value]
        end,
        cookie: -> (data, field) { data.fetch(field.lookup, MISSING) },
        body: -> (data, field) { data.equal?(MISSING) ? MISSING : data.fetch(field.lookup, MISSING) }
      }.freeze

      class << self
        # @return [ErrorDetail] for text with a NUL byte; the text is not repeated
        def nul(loc) = ErrorDetail.new(type: "null_byte", loc: loc, msg: "Input should not hold a NUL byte")

        # @return [ErrorDetail] for an adapter's or caster's issue; `fields` maps a model's first
        #   path element to its wire name
        def detail(issue, prefix, fields = nil)
          ErrorDetail.new(type: issue.type, loc: loc(prefix, issue.path, fields), msg: issue.message, input: issue.input, ctx: issue.ctx)
        end

        # @param failure [Adornment::Model::Failure]
        # @return [Array<ErrorDetail>] one per error, as {.detail} builds them from its issues
        def model_details(failure, prefix, fields = nil)
          failure.errors.map { |error| ErrorDetail.from_model(error, loc(prefix, error.path, fields)) }
        end

        private

        # `prefix` then the path (names as frozen Strings, the first one as its wire name in `fields`).
        def loc(prefix, path, fields)
          loc = prefix.dup
          path.each do |element|
            loc << if element.is_a?(Integer) then element
                   elsif element.is_a?(Symbol) then element.name
                   else element.to_s
                   end
          end
          if fields && !path.empty?
            first = loc[prefix.size]
            field = fields.find { |f| f.name == first }
            loc[prefix.size] = field.wire if field
          end
          loc
        end
      end

      # The names of a source that a flattened model does not receive as extra input: those other
      # parameters, security schemes or a JSON:API selection (`pattern`: `fields[TYPE]`) read.
      Claimed = Data.define(:names, :pattern) do
        def include?(key) = names.include?(key) || (pattern ? pattern.match?(key) : false)
      end

      # A compiled parameter read from the request: its documentation (for OpenAPI) and how it is
      # read and validated. Runtime reading and the OpenAPI generator share this one
      # representation. Subclasses differ only in where the raw value comes from.
      #
      # @!attribute [r] frame
      #   @return [Class, nil] the dependency class whose constructor declares it; nil for the action
      # @!attribute [r] key
      #   @return [String, nil] the wire name (query/header/cookie/form name, embed key)
      # @!attribute [r] lookup
      #   @return [String, nil] the key read from the source (the env key for headers)
      # @!attribute [r] fields
      #   @return [Array<Field>, nil] for a model read field by field: its fields
      # @!attribute [r] claimed
      #   @return [Claimed, nil] for such a model: the names the operation reads from the source
      #     otherwise (every other name is passed to the model's adapter); nil for header models
      # @!attribute [r] required
      #   @return [Boolean] whether an absent value is an error: true unless the annotation has a
      #     `default:` (the method's own Ruby default never counts)
      # @!attribute [r] default
      #   @return [Object, Proc] the annotation's default, deep-frozen when declared and shared by every
      #     request, or a factory called for each request that omits the value (its result deep-frozen)
      # @!attribute [r] nilable
      #   @return [Boolean] whether the type is `Optional[T]`: an explicit JSON null is nil
      # @!attribute [r] validators
      #   @return [Array<#call>] compiled validation plugin checks, run after coercion
      # @!attribute [r] pick
      #   @return [#call, nil] how the value is found in its source (an entry of {PICKS}), chosen at build
      # @!attribute [r] holds_any
      #   @return [Boolean] whether an `Any` is somewhere in the type: then {Scan.unfit} looks at the value
      # @!attribute [r] options
      #   @return [Hash{Symbol => Object}] the options supplied to the annotation (`default:`, `alias:`,
      #     documentation; the constraints are the caster's): a compact copy, so the compiled app
      #     holds no declaration-time objects
      Param = Data.define(:name, :kind, :source, :frame, :type, :options, :key, :lookup, :list_lookup, :index, :loc,
                          :caster, :adapter, :list, :nilable, :validators, :default, :required, :embedded,
                          :fields, :claimed, :pick, :holds_any) do
        # @param generator [Adornment::Model::JSONSchema::Generator, nil] where nested models of a value go
        # @return [Hash] JSON Schema of the parameter's type
        def json_schema(generator = nil) = adapter ? adapter.json_schema : caster.json_schema(generator)

        # Reads the parameter into `out[name]`.
        # @return [Array<ErrorDetail>, nil] the errors, or nil when it is valid
        def read(_ctx, _values, _out) = raise(NotImplementedError)

        private

        # Validates a raw value into `out`; allocates only on failure.
        def accept(value, out)
          if value.equal?(MISSING)
            return [ErrorDetail.new(type: "missing", loc: loc, msg: "Field required")] if required

            out[name] = default.is_a?(Proc) ? Adornment.immutable_copy(default.call) : default
            return nil
          end
          if value.nil? && nilable
            out[name] = nil
            return nil
          end

          if adapter
            return [ErrorDetail.new(type: "model_attributes_type", loc: loc, msg: ModelAdapter::MODEL_MESSAGE, input: value)] unless value.is_a?(Hash)

            if adapter.instance_of?(ModelAdapter) # the model's own result: no Schema::Result or Issue
              cast = adapter.read(value)
              return Runtime.model_details(cast, loc, fields) if cast.instance_of?(Model::Failure)
            else
              result = adapter.validate(value)
              return result.issues.map { |issue| Runtime.detail(issue, loc, fields) } unless result.success?

              cast = result.value
            end
          else
            cast = caster.call(value)
            return Runtime.model_details(cast, loc) if cast.instance_of?(Model::Failure)
            return cast.issues.map { |issue| Runtime.detail(issue, loc) } if cast.instance_of?(Refused)
          end
          issue = unfit(value) if holds_any
          return [Runtime.detail(issue, loc, fields)] if issue

          store(cast, out)
        end

        # The value its type accepted, checked by the validation plugins.
        def store(cast, out)
          unless validators.empty? # plugin checks: the first one that fails reports its issues
            validators.each do |validator|
              issues = validator.call(cast)
              return issues.map { |issue| Runtime.detail(issue, loc) } if issues && !issues.empty?
            end
          end

          out[name] = cast
          nil
        end

        def unfit(value) = Scan.unfit(value)
      end

      # `Path[T]`: a raw template segment, by its index in the template.
      class PathParam < Param
        def read(_ctx, values, out)
          value = values[index]
          value.include?("\0") ? [Runtime.nul(loc)] : accept(value, out)
        end
      end

      # A value under one key of a source: query, header, cookie, form and upload parameters, and
      # embedded body parameters.
      class KeyedParam < Param
        def read(ctx, _values, out)
          data = ctx.source(source)
          return nil if data.instance_of?(Sources::Failure) # reported once by the phase
          return nil if embedded && !(data.equal?(MISSING) || data.is_a?(Hash)) # likewise

          accept(pick.call(data, self), out)
        end
      end

      # `Header[T]`: a header's value. Text with a NUL byte is refused (the other keyed sources
      # refuse it when they are parsed: {Sources.nul?}).
      class HeaderParam < KeyedParam
        def read(ctx, _values, out)
          env = ctx.source(:header)
          env[lookup]&.include?("\0") ? [Runtime.nul(loc)] : accept(pick.call(env, self), out)
        end
      end

      # A model whose fields are read one by one from a source (`Query[FiltersIn]`). The adapter
      # gets the declared fields (lists with every value, scalars with the last) and, for query,
      # form and cookie models, every other name of the source that no other parameter reads, so
      # its own extra-field policy can apply.
      class ModelParam < Param
        def read(ctx, _values, out)
          data = ctx.source(source)
          return nil if data.instance_of?(Sources::Failure)

          return [Runtime.nul(loc)] if source == :header && fields.any? { |field| data[field.lookup]&.include?("\0") }

          nested = ctx.source(:nested_query) if fields.any?(&:nested)
          return [Runtime.detail(nested.issue, loc)] if nested.instance_of?(Sources::Failure)

          input = {}
          fields.each do |field|
            value = field.nested ? nested.fetch(field.lookup, MISSING) : pick.call(data, field)
            input[field.name] = value unless value.equal?(MISSING)
          end
          unless claimed.nil? # nil for header models: the env holds far more than headers
            data.each do |key, value|
              next if input.key?(key) || claimed.include?(key) || fields.any? { |field| field.part?(key) }

              input[key] = if value.is_a?(Array) then value.map { |v| v.nil? ? "" : v }
                           elsif value.nil? then ""
                           else value
                           end
            end
          end
          accept(input, out)
        end

        private

        # Only its fields: a name the model does not declare is ignored, whatever its value.
        def unfit(input) = super(input.slice(*fields.map(&:name)))
      end

      # The whole JSON body (one `Body` parameter that is not embedded). An absent body takes the
      # annotation's default; an explicit `null` is a value.
      class BodyParam < Param
        def read(ctx, _values, out)
          data = ctx.source(:body)
          return nil if data.instance_of?(Sources::Failure)
          return store(data, out) if data.is_a?(Model::InstanceMethods) # valid already: {Sources.body} read it in one step

          accept(data, out)
        end

        # @return [#read, nil] {ModelAdapter#text}
        def text = (adapter.text if adapter.instance_of?(ModelAdapter))
      end

      # What an operation reads from a request, in this order: the credential of every security
      # scheme it needs, so a request without one is a 401 whatever else is wrong with it and
      # nothing of it has been parsed or built; then every dependency's parameters, so the
      # dependencies can be built before the action's own parameters, path ones included, are
      # validated.
      class Plan
        # One step of building the dependencies when one has an `Around()` method: a node, whether it is
        # opened (or only resolved), and the action's keyword for its value (nil when the action takes none).
        Step = Data.define(:node, :opens, :keyword)

        # One phase: its parameters, the sources it reads first (their issues are reported there),
        # and whether it checks that an embedded body is an object.
        Phase = Data.define(:params, :new_sources, :body_check) do
          def empty? = params.empty?
        end

        SOURCE_LOC = { query: "query", header: "header", cookie: "cookie", body: "body", form: "body" }.freeze

        # @return [Array<Param>] every read parameter (action and dependencies), for OpenAPI
        attr_reader :params
        # @return [Array<Array(Symbol, Symbol)>] the action's injected parameters: [name, kind]
        attr_reader :injected
        # @return [Array<Class>] the dependency classes the operation may build
        attr_reader :dependencies
        # @return [Array<Node>] built before the action's own parameters: `dependencies:` of the
        #   app, the endpoint and the operation, then the action's `Dep`/`Security` parameters
        attr_reader :roots
        # @return [Boolean] whether the form is multipart (an `Upload` is declared)
        attr_reader :multipart

        def initialize(params:, injected:, dependencies:, roots:, multipart:)
          @params = params.freeze
          @injected = injected.freeze
          @dependencies = dependencies.freeze
          @roots = roots.freeze
          @multipart = multipart
          @credentials = credentials(roots, true).freeze
          @built = roots.grep_v(SchemeNode).freeze
          @steps = steps(@built)
          early, late = params.partition(&:frame)
          @early = phase(early, NONE)
          @late = phase(late, early.map(&:source).uniq)
          freeze
        end

        # @return [Boolean] whether the action takes no keyword at all
        def empty? = @params.empty? && @injected.empty? && @roots.empty?

        # @return [Array<Symbol>] the keywords {#call} gives the action
        def keywords = @late.params.map(&:name) + @roots.filter_map(&:name) + @injected.map(&:first)

        # @return [Boolean] whether reading needs a {Context} (anything but path values)
        def contextual? = !@injected.empty? || !@roots.empty? || @params.any? { |param| param.source != :path }

        # @return [Boolean] whether a dependency has an `Around()` method: {#around} is for these, {#call} for the others
        def around? = !@steps.nil?

        # Reads, resolves and injects everything the action takes into `kwargs`: every declared
        # keyword gets a value (the annotation's default for absent optional ones), so the method's
        # own Ruby defaults never apply.
        # @return [Array<ErrorDetail>] validation errors (empty when the action can run)
        def call(ctx, values, kwargs)
          details = before(ctx, values, kwargs)
          return details unless details.empty?

          @built.each do |node|
            value = node.resolve(ctx)
            kwargs[node.name] = value if node.name
          end
          after(ctx, values, kwargs)
        end

        # {#call} for an operation with an `Around()` method: yields the action's keywords inside it. An
        # error in the action's own parameters is raised, so the method sees it as it sees every other one;
        # an error in the dependencies' parameters comes before any of them is built.
        # @return [Object] what the block returned
        # @raise [RequestValidationError]
        def around(ctx, values)
          kwargs = {}
          fit!(before(ctx, values, kwargs))
          build(ctx, kwargs, 0) do
            fit!(after(ctx, values, kwargs))
            yield kwargs
          end
        end

        private

        # What comes before a dependency is built: the credentials, then the dependencies' parameters.
        # @return [Array<ErrorDetail>]
        def before(ctx, values, kwargs)
          @credentials.each do |node, name|
            value = node.resolve(ctx)
            kwargs[name] = value if name
          end
          details = @early.empty? ? NO_DETAILS : read(@early, ctx, values, nil)
          details.empty? ? details : details + read(@late, ctx, values, kwargs) # one response with every error
        end

        # What comes after they are built: the action's own parameters, then the injected values.
        # @return [Array<ErrorDetail>]
        def after(ctx, values, kwargs)
          details = @late.empty? ? NO_DETAILS : read(@late, ctx, values, kwargs)
          @injected.each { |name, kind| kwargs[name] = Runtime.inject(kind, ctx, NO_SCOPES) } if details.empty?
          details
        end

        def fit!(details)
          raise RequestValidationError.of(details) unless details.empty?
        end

        # Takes the steps from `at` on, each `Around()` method around those after it, and the block last.
        def build(ctx, kwargs, at, &action)
          while (step = @steps[at])
            at += 1
            return step.node.open(ctx) { build(ctx, kwargs, at, &action) } if step.opens

            value = step.node.resolve(ctx)
            kwargs[step.keyword] = value if step.keyword
          end
          yield
        end

        # The dependencies in the order {#call} builds them, each after its own.
        # @return [Array<Step>, nil] nil when none has an `Around()` method
        def steps(roots)
          seen = {}.compare_by_identity
          all = roots.flat_map { |root| [*steps_to(root, seen), Step.new(node: root, opens: false, keyword: root.name)] }
          all.freeze if all.any?(&:opens)
        end

        def steps_to(node, seen)
          return [] if seen.key?(node.key)

          seen[node.key] = true
          node.children.flat_map { |child| steps_to(child, seen) } << Step.new(node: node, opens: node.is_a?(AroundNode), keyword: nil)
        end

        # The security schemes the roots reach, in the order they are asked for their credential,
        # each with the action's keyword for it (nil for one a dependency takes: it is kept in the
        # request cache for that dependency). A stub is no scheme, and builds nothing below it.
        # @return [Array<Array(SchemeNode, Symbol or nil)>]
        def credentials(nodes, top)
          nodes.flat_map do |node|
            node.instance_of?(SchemeNode) ? [[node, (node.name if top)].freeze] : credentials(node.children, false)
          end
        end

        def phase(params, read_before)
          sources = params.map(&:source).uniq - [:path]
          Phase.new(params: params.freeze, new_sources: (sources - read_before).freeze,
                    body_check: sources.include?(:body) && !read_before.include?(:body) && params.any?(&:embedded))
        end

        # `out` nil: each dependency's parameters go to its frame in the context.
        def read(phase, ctx, values, out)
          details = nil
          phase.new_sources.each do |source|
            data = ctx.source(source)
            (details ||= []) << Runtime.detail(data.issue, [SOURCE_LOC.fetch(source)]) if data.instance_of?(Sources::Failure)
          end
          if phase.body_check
            data = ctx.source(:body)
            unless data.equal?(MISSING) || data.is_a?(Hash) || data.instance_of?(Sources::Failure)
              (details ||= []) << ErrorDetail.new(type: "model_attributes_type", loc: ["body"], msg: ModelAdapter::MODEL_MESSAGE, input: data)
            end
          end
          phase.params.each do |param|
            failed = param.read(ctx, values, out || ctx.frame(param.frame))
            (details ||= []).concat(failed) if failed
          end
          details || NO_DETAILS
        end
      end

      class << self
        # The value of an injected parameter (`Request`, `Response`, `SecurityScopes`).
        # @param security_scopes [Security::SecurityScopes] the scopes required on the way to it
        #   (built once per node when the app is built; none for the action itself)
        def inject(kind, ctx, security_scopes)
          case kind
          when :request then ctx.request
          when :response then ctx.response
          else security_scopes
          end
        end
      end

      NO_SCOPES = Security::SecurityScopes.new(scopes: NONE)
    end
  end
end
