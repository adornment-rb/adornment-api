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
        if direction == :output
          @renamed = Model::Shared::Wire.renames?(model) # a field has a `key:` of its own
          @reader = Reader::Plan.build(model)
          # {#render}'s one pass, generated now: requests compile nothing
          @variant ? @variant.compile_wire! : model.__model_compile_to_h!
        end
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
      # declared fields); a Hash or an application object is read field by field ({Reader}),
      # validated, then dumped.
      # @return [Schema::Result] the dumped output (JSON-compatible): Symbol keys, or String keys
      #   for a class whose names differ outside Ruby
      def serialize(value)
        dumped = render(value)
        return Schema::Result.new(value: dumped, issues: NO_ISSUES) unless dumped.instance_of?(Model::Failure)

        Schema::Result.new(value: nil, issues: dumped.errors.map { |error| ModelAdapter.issue(error) }.freeze)
      end
      alias dump serialize

      # {#serialize} without its Result: the dumped output, or the model's Failure. A value read
      # field by field is validated and dumped in one pass (`validate_to_h`, or the casing's
      # `validate_to_wire`: no instance).
      # @api private
      # @return [Hash, Adornment::Model::Failure]
      # @raise [ResponseValidationError] when two map keys are one in the casing
      def render(value)
        return cased_render(value) if @variant
        return @renamed ? Model::Shared::Wire.dump(@model, value) : @model.__model_dump(value) if value.is_a?(@model)

        input = @reader ? @reader.read(value) : Reader.read(@model, value)
        return @model.validate_to_h(input) unless @renamed

        result = @model.validate(input)
        result.instance_of?(Model::Failure) ? result : Model::Shared::Wire.dump(@model, result)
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

      private

      # Output in a casing: an instance is written as it is; anything else is read field by field,
      # then validated and written in one pass.
      def cased_render(value)
        return @variant.to_wire(value) if value.is_a?(@model)

        @variant.validate_to_wire(@reader ? @reader.read(value) : Reader.read(@model, value))
      rescue Model::Casing::KeyConflict => e
        raise ResponseValidationError, e.message
      end
    end

    # Reads application values (a Hash with String or Symbol keys, a Struct, a Data, any object
    # with readers) into the String-keyed input a Model class validates, guided by the class's IR:
    # for each declared field, the Hash's key (its name outside Ruby or its Ruby one) or the
    # object's public reader of the same name; a
    # field neither has is left missing (its default applies). Nested models, list items and map
    # values are read the same way; a list may be any object with `to_ary` (a loaded ORM
    # association). Instances of the declared class (or a subclass) are kept as they are. Only
    # declared readers are called, never an attribute enumeration.
    # @api private
    module Reader
      class << self
        # @param model [Class]
        # @return [Object] the input for `model.validate` (the value itself when it cannot be read)
        def read(model, value)
          return value if value.is_a?(model)

          if value.is_a?(Hash)
            input = {}
            model.schema[:fields].each do |field|
              key = Model::IR.key(field)
              found = if value.key?(key) then value[key]
                      elsif value.key?(field[:name]) then value[field[:name]]
                      elsif value.key?(field[:name].name) then value[field[:name].name]
                      else next
                      end
              input[key] = node(field[:type], found) unless Model::Unset.equal?(found)
            end
            return input
          end
          return value if value.nil? || PLAIN.any? { |type| value.is_a?(type) }

          input = {}
          model.schema[:fields].each do |field|
            next unless value.respond_to?(field[:name])

            found = value.public_send(field[:name])
            input[Model::IR.key(field)] = node(field[:type], found) unless Model::Unset.equal?(found)
          end
          input
        end

        PLAIN = [String, Symbol, Numeric, Array, TrueClass, FalseClass].freeze
        # The node kinds {#node} converts; any other value is passed as it is.
        READ = %i[dto list map].freeze
        private_constant :PLAIN, :READ

        private

        def node(type, value)
          return value if value.nil?

          case type[:kind]
          when :dto then read(type[:class], value)
          when :list
            return value if value.instance_of?(Array) && !READ.include?(type[:item][:kind]) # its items are read as they are

            value = value.to_ary if !value.is_a?(Array) && value.respond_to?(:to_ary)
            value.is_a?(Array) ? value.map { |item| node(type[:item], item) } : value
          when :map
            value.is_a?(Hash) ? value.transform_values { |item| node(type[:value], item) } : value
          else value
          end
        end
      end

      # {Reader.read} for one Model class, compiled from its IR when an output adapter is built:
      # each field's String key, Symbol and nested reader are looked up once, not per value.
      # It reads exactly what {Reader.read} reads.
      class Plan
        ABSENT = Object.new.freeze

        # @param model [Class]
        # @return [Plan] frozen, with every nested plan
        def self.build(model)
          plans = {}.compare_by_identity
          plan = plan(model, plans)
          plans.each_value(&:freeze)
          plan
        end

        # @param plans [Hash{Class => Plan}] the plans built so far (a model may contain itself)
        def self.plan(model, plans)
          return plans[model] if plans.key?(model)

          plans[model] = new(model) # before its fields: a field may lead back to it
          plans[model].compile(plans)
        end

        def initialize(model)
          @model = model
          @fields = nil
        end

        # @api private
        # @return [Plan] self
        def compile(plans)
          @fields = @model.schema[:fields].map do |field|
            key = Model::IR.key(field)
            [key, field[:name], Plan.node(field[:type], plans), (field[:name].name if field.key?(:key))].freeze
          end.freeze
          self
        end

        # @return [Object] what {Reader.read} returns for `value`
        def read(value)
          return value if value.is_a?(@model)
          return read_hash(value) if value.is_a?(Hash)
          return value if value.nil? || PLAIN.any? { |type| value.is_a?(type) }

          input = {}
          @fields.each do |key, name, node|
            next unless value.respond_to?(name)

            found = value.public_send(name)
            next if Model::Unset.equal?(found)

            input[key] = node.nil? || found.nil? ? found : node.read(found)
          end
          input
        end

        # @return [#read, nil] how a field's value is read; nil when it is passed as it is
        def self.node(type, plans)
          case type[:kind]
          when :dto then plan(type[:class], plans)
          when :list then ListNode.new(item: node(type[:item], plans))
          when :map then MapNode.new(value_node: node(type[:value], plans))
          end
        end

        PLAIN = [String, Symbol, Numeric, Array, TrueClass, FalseClass].freeze

        private

        def read_hash(value)
          input = {}
          exact = value.instance_of?(Hash) # fetch reads a plain Hash as key? and [] do
          @fields.each do |key, name, node, text|
            if exact
              found = value.fetch(key, ABSENT)
              found = value.fetch(name, ABSENT) if ABSENT.equal?(found)
              found = value.fetch(text, ABSENT) if text && ABSENT.equal?(found)
              next if ABSENT.equal?(found)
            elsif value.key?(key) then found = value[key]
            elsif value.key?(name) then found = value[name]
            elsif text && value.key?(text) then found = value[text]
            else next
            end
            next if Model::Unset.equal?(found)

            input[key] = node.nil? || found.nil? ? found : node.read(found)
          end
          input
        end
      end

      # A list field: its items read by `item` (nil: as they are, so a plain Array is not copied).
      ListNode = Data.define(:item) do
        def read(value)
          return value if item.nil? && value.instance_of?(Array)

          value = value.to_ary if !value.is_a?(Array) && value.respond_to?(:to_ary)
          return value unless value.is_a?(Array)

          return value.map { |element| element } unless item

          value.map { |element| element.nil? ? element : item.read(element) }
        end
      end

      # A map field: its values read by `value_node` (nil: as they are).
      MapNode = Data.define(:value_node) do
        def read(value)
          return value unless value.is_a?(Hash)

          value.transform_values { |element| value_node.nil? || element.nil? ? element : value_node.read(element) }
        end
      end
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
