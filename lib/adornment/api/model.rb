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
      # @return [Schema::Issue]
      def self.issue(error)
        Schema::Issue.new(type: error.code.name, path: error.path, message: error.message, input: error.input, ctx: error.ctx)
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
        @parsed = json && !own_validate?
        # What writes its output under other names than the Ruby ones: the casing, or a field's own `key:`.
        @writer = @variant || (model.cased(:declared) if Model::Serializer.renames?(model))
        # {#render}'s one pass, generated now: requests compile nothing
        (@writer ? @writer.compile_attributes! : model.__model_compile_attributes!) if direction == :output
        freeze
      end

      # @return [Boolean] whether the class reads input with a `validate` of its own (a casing never calls one)
      # @api private
      def own_validate? = @casing.nil? && Model::Compilation.own?(@model, :validate)

      # What takes JSON text to an instance (`read`), or an output to JSON text (`write`), in one step, and gives
      # nil for what {#read} or {#render} has to look at.
      # @api private
      # @return [#read, #write, nil] nil without a gem that does it (adornment-model-native), and for a class that
      #   the gem leaves to Ruby
      def text
        gem = @direction == :output ? Model.json_writer : Model.json_reader
        gem&.build(@model, @casing || :declared)
      end

      # Reads input, in the adapter's casing when it has one. A parsed JSON body is read by the rules of the
      # model's `validate_json`: JSON has only text for a Time, a Date and a map's key, so a strict class takes it.
      # @api private
      # @return [Object, Adornment::Model::Failure] the instance, or the errors
      def read(input)
        if !@parsed then (@variant || @model).validate(input)
        elsif @variant then @variant.__send__(:json, input)
        else @model.__model_json(input)
        end
      end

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
        result = read(input)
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
    end

    # A parameter's type (a scalar, `List[...]`, `Optional[...]`, a model for Body lists),
    # validated by an {Adornment::Model::TypeAdapter}, so that parameters and model fields share
    # one implementation of each type: the same coercions, constraints, codes and messages. A value
    # parameter is itself a Field ({Parameter}), compiled as it is.
    # @api private
    class Caster
      # @return [Adornment::Model::TypeAdapter]
      attr_reader :adapter
      # @return [Symbol, nil] the casing of the models and maps in the value (JSON bodies)
      attr_reader :casing

      # @param type [Object, Adornment::Model::Field] the declared type, or a built Field
      # @param casing [Symbol, nil] the casing of a JSON body
      # @param constraints [Hash] the type's own keywords, as `Field` takes them (types only)
      # @raise [Adornment::Model::DefinitionError]
      def initialize(type, casing: nil, **constraints)
        adapter = Model::TypeAdapter.new(type, casing: casing || :declared, **constraints)
        # Only the type of a JSON body holds model classes, and only their fields read parsed JSON in another way
        # ({ModelAdapter#read}).
        @adapter = adapter.for_json || adapter
        @casing = casing
        freeze
      end

      # @return [Object, Adornment::Model::Failure] the value as the type stores it, or the errors
      def call(value) = @adapter.validate(value)

      # @param generator [Adornment::Model::JSONSchema::Generator, nil] places nested models
      #   (OpenAPI components)
      # @return [Hash]
      def json_schema(generator = nil) = @adapter.json_schema(generator)
    end
  end
end
