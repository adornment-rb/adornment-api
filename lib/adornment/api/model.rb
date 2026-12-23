# frozen_string_literal: true

module Adornment
  module API
    # adornment-model integration: Model classes are the default models of adornment-api. They
    # plug in through the ordinary schema adapter boundary ({Schema}), like any third-party schema
    # library, plus a few optional adapter methods that adornment-api uses when present:
    #
    # - `for_input(transport)`: the adapter for a request source; `:text` (query, header, cookie,
    #   form) or `:json` (a JSON body). A Model class validates both with its own `mode:` (lax by
    #   default: text and JSON values are coerced by the model's lax rules).
    # - `for_output`: the adapter for responses.
    # - `serialize(value)`: renders any return value (a Model instance, a Hash or an application
    #   object), instead of `dump` on a plain Hash.
    # - `model_fields`: `[[name, list?, nested?], ...]`, the fields of a model read field by field
    #   (`Query[Filters]`), so extraction never reverse-engineers JSON Schema.
    #
    # Adapters without them (dry-rb, custom ones) work as before.
    #
    # Input validation errors become 422 errors; output errors are server-side
    # {ResponseValidationError}s. A model error maps to {Schema::Issue}: `code` → `type`.
    #
    # Models are read with String keys (`keys: :string`, the default): a class declared
    # `keys: :symbol` is a definition problem when the app is built.
    class ModelAdapter
      # The message of a value that should be an object and is not.
      MODEL_MESSAGE = "Input should be a valid dictionary or object to extract fields from"

      # @return [Boolean]
      def self.handles?(schema) = Model.model?(schema)

      # @param error [Adornment::Model::Error]
      # @param prefix [Array] prepended to its path
      # @return [Schema::Issue]
      def self.issue(error, prefix = NO_PATH)
        Schema::Issue.new(type: error.code.name, path: prefix.empty? ? error.path : prefix + error.path, message: error.message,
                          input: error.input, ctx: error.ctx)
      end

      # @param model [Class]
      # @param casing [Symbol]
      # @return [Adornment::Model::Casing::Variant]
      # @raise [Adornment::Model::DefinitionError] also for an engine that compiles no casings
      def self.cased(model, casing)
        model.cased(casing)
      rescue Model::Engine::Unsupported => e
        raise Model::DefinitionError, e.message
      end

      # @return [Class] the Model class
      attr_reader :model
      # @return [Symbol] :input or :output
      attr_reader :direction
      # @return [Symbol, nil] the casing of its JSON ({Casing}); nil: the declared names
      attr_reader :casing

      # @param model [Class]
      # @param direction [Symbol] :input or :output
      # @param json [Boolean] whether input comes from a JSON body (else from a text source)
      # @param casing [Symbol, nil] the casing of a JSON body or response
      # @raise [Adornment::Model::DefinitionError] for a declaration that cannot compile, or two
      #   fields the casing names alike
      #   (or a casing its engine cannot compile)
      def initialize(model, direction = :input, json: true, casing: nil)
        model.__model_compile! # compiled when the app is built; declaration problems raise here
        unless model.model_config.keys == :string
          raise Model::DefinitionError, "#{model.name || model.inspect}: adornment-api reads models with String keys; " \
                                        "remove keys: :symbol"
        end
        @model = model
        @direction = direction
        @json = json
        @casing = casing
        @variant = casing && ModelAdapter.cased(model, casing) # compiled now, with every class inside it
        # What writes its output under other names than the Ruby ones: the casing, or a field's own `key:`.
        @writer = @variant || (model.cased(:declared) if Model::Serializer.renames?(model))
        # {#render}'s one pass, generated now: requests compile nothing
        (@writer ? @writer.compile_attributes! : model.__model_compile_attributes!) if direction == :output
        freeze
      end

      # @return [Class, Adornment::Model::Casing::Variant] what reads its input: the class, or the
      #   class in the adapter's casing (`validate` gives an instance or a Failure, either way)
      # @api private
      def reader = @variant || @model

      # @param transport [Symbol] :text or :json
      # @return [ModelAdapter]
      def for_input(transport)
        json = transport == :json
        @direction == :input && json == @json ? self : ModelAdapter.new(@model, :input, json: json, casing: @casing)
      end

      # @return [ModelAdapter]
      def for_output = @direction == :output ? self : ModelAdapter.new(@model, :output, casing: @casing)

      # @param casing [Symbol, nil]
      # @return [ModelAdapter] this adapter with its JSON in `casing`
      def with_casing(casing) = casing == @casing ? self : ModelAdapter.new(@model, @direction, json: @json, casing: casing)

      # Builds the instance from input (in the adapter's casing, when it has one); errors locate
      # the input as sent.
      # @return [Schema::Result] the instance as the value
      def validate(input)
        result = reader.validate(input)
        return Schema::Result.new(value: result, issues: NO_ISSUES) unless result.failure?

        Schema::Result.new(value: nil, issues: result.errors.map { |error| ModelAdapter.issue(error) }.freeze)
      end

      # Validates and dumps a return value: an instance of the class is dumped as it is (its
      # declared fields); a Hash or an application object (an ORM row, a Struct, anything with
      # the declared readers) is read field by field and validated on the way.
      # @return [Schema::Result] the dumped output (JSON-compatible): Symbol keys, or String keys
      #   for a class whose names differ outside Ruby
      def serialize(value)
        dumped = render(value)
        return Schema::Result.new(value: dumped, issues: NO_ISSUES) unless dumped.instance_of?(Model::Failure)

        Schema::Result.new(value: nil, issues: dumped.errors.map { |error| ModelAdapter.issue(error) }.freeze)
      end
      alias dump serialize

      # {#serialize} without its Result: the dumped output, or the model's Failure. The model reads,
      # validates and dumps the value in one pass (no instance).
      # @api private
      # @return [Hash, Adornment::Model::Failure]
      # @raise [ResponseValidationError] when two map keys are one in the casing
      def render(value)
        @writer ? @writer.validate_attributes_to_wire(value) : @model.validate_attributes_to_h(value)
      rescue Model::Casing::KeyConflict => e
        raise ResponseValidationError, e.message
      end

      # @return [Hash] the standalone JSON Schema of the model in this adapter's direction (nested
      #   models under `$defs`). OpenAPI documents place model schemas in components instead.
      def json_schema(label = nil)
        schema = @variant ? @variant.json_schema(mode: @direction) : @model.json_schema(mode: @direction).except("$schema")
        label ? schema.merge("title" => label.split(".").last) : schema
      end

      # @return [String, nil] the class name ("Shop::ItemOut" => "Shop.ItemOut")
      def default_name = @model.name&.gsub("::", ".")

      # @return [Class, Array(Class, Symbol)]
      def identity = @casing ? [@model, @casing] : @model

      # The node kinds whose values are objects ({#model_fields}).
      NESTED = %i[dto map any].freeze

      # @return [Array<Array(String, Boolean, Boolean)>] the fields: [name outside Ruby (in the
      #   casing), list?, whether its value may be an object]
      def model_fields
        @model.schema[:fields].map do |field|
          type = field[:type]
          nodes = type[:kind] == :any_of ? type[:members].map(&:node) : [type]
          [Model::Casing.key(@model, field, @casing), type[:kind] == :list, nodes.any? { |node| NESTED.include?(node[:kind]) }]
        end
      end

      NO_ISSUES = [].freeze
      NO_PATH = [].freeze
    end

    # A parameter's type (a scalar, `List[...]`, `Optional[...]`, a model for Body lists),
    # validated by an {Adornment::Model::TypeAdapter}, so that parameters and model fields share
    # one implementation of each type: the same coercions, constraints, codes and messages. A value
    # parameter is itself a Field ({Parameter}), compiled as it is. `call(value, path,
    # issues)` returns the value or {FAIL}; with `issues` (an Array) it appends {Schema::Issue}s.
    # @api private
    class Caster
      FAIL = Object.new
      def FAIL.inspect = "Adornment::API::Caster::FAIL"
      FAIL.freeze
      # What {#try} returns when it cannot tell: the adapter decides.
      UNDECIDED = Object.new.freeze

      # The scalar kinds {#try} reads.
      SCALARS = %i[integer float string boolean].freeze
      # The constraints {#try} checks with adornment-model's own predicates (`pattern:` is left
      # to the adapter: it may time out).
      CHECKED = %i[gt ge lt le min_length max_length in min_items max_items].freeze
      NODE_KEYS = %i[kind nullable constraints shown validators item].freeze

      # @return [Adornment::Model::TypeAdapter]
      attr_reader :adapter
      # @return [Symbol, nil] the casing of the models and maps in the value (JSON bodies)
      attr_reader :casing

      # @param type [Object, Adornment::Model::Field] the declared type, or a built Field
      # @param casing [Symbol, nil] the casing of a JSON body
      # @param constraints [Hash] the type's own keywords, as `Field` takes them (types only)
      # @raise [Adornment::Model::DefinitionError]
      def initialize(type, casing: nil, **constraints)
        @adapter = Model::TypeAdapter.new(type, casing: casing || :declared, **constraints)
        node = @adapter.node
        @casing = casing
        lax = @adapter.model.model_config.mode == :lax
        @scalar = lax && scalar?(node) ? node : nil
        @list = lax && !@scalar && node[:kind] == :list && plain?(node) && scalar?(node[:item]) ? node : nil
        freeze
      end

      def call(value, path, issues)
        cast = try(value)
        return cast unless cast.equal?(UNDECIDED)

        cast = @adapter.validate(value)
        return cast unless cast.instance_of?(Model::Failure)

        issues&.concat(cast.errors.map { |error| ModelAdapter.issue(error, path || ModelAdapter::NO_PATH) })
        FAIL
      end

      # The value the adapter returns for a valid scalar or list of scalars, without building its
      # model instance; {UNDECIDED} for anything else (invalid values, nil, other types). It runs
      # adornment-model's own coercers and constraint predicates, in its generated code's order.
      # @return [Object]
      def try(value)
        if @scalar then scalar(@scalar, value)
        elsif @list then list(@list, value)
        else UNDECIDED
        end
      end

      # @param generator [Adornment::Model::JSONSchema::Generator, nil] places nested models
      #   (OpenAPI components)
      # @return [Hash]
      def json_schema(generator = nil) = @adapter.json_schema(generator)

      private

      def plain?(node) = node[:validators].empty? && (node.keys - NODE_KEYS).empty? && (node[:constraints].keys - CHECKED).empty?

      def scalar?(node) = SCALARS.include?(node[:kind]) && plain?(node)

      # The exact type check of adornment-model's generated code; anything else goes through the
      # kind's lax coercer.
      def exact?(kind, value)
        case kind
        when :integer then value.is_a?(::Integer)
        when :float then value.is_a?(::Float)
        when :string then value.instance_of?(::String)
        else true.equal?(value) || false.equal?(value)
        end
      end

      def scalar(node, value)
        kind = node[:kind]
        unless exact?(kind, value)
          value = Model::Coerce::LAX.fetch(kind).coerce(value)
          return UNDECIDED if Model::INVALID.equal?(value)
        end
        return UNDECIDED if kind == :float && !value.finite?
        return UNDECIDED if kind == :string && !Model::Text.valid?(value)
        return UNDECIDED unless holds?(node, value)

        kind == :string && !value.frozen? ? value.dup.freeze : value
      end

      def list(node, value)
        return UNDECIDED unless value.instance_of?(Array) && holds?(node, value)

        item = node[:item]
        out = nil
        value.each_with_index do |element, index|
          cast = scalar(item, element)
          return UNDECIDED if cast.equal?(UNDECIDED)

          (out ||= value.dup)[index] = cast unless cast.equal?(element)
        end
        if out then out.freeze
        else value.frozen? ? value : value.dup.freeze
        end
      end

      def holds?(node, value)
        constraints = node[:constraints]
        constraints.empty? || constraints.all? { |option, limit| Model::Constraints::OPTIONS.fetch(option).holds.call(value, limit) }
      end
    end
  end
end
