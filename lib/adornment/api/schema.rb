# frozen_string_literal: true

module Adornment
  module API
    # The schema adapter protocol. Every model input, output and error body goes through an
    # adapter, so another schema library plugs in with {Schema.register} and touches no other code.
    #
    # adornment-model classes are registered when the gem loads ({ModelAdapter});
    # `require "adornment/api/dry"` adds dry-rb adapters.
    #
    # An adapter class responds to `handles?(schema)` and `new(schema)`. Instances respond to:
    # - `validate(input) => Result` (inputs: validate and coerce);
    # - `dump(value) => Result` (outputs: validate a Hash and drop undeclared keys);
    # - `json_schema(label = nil) => Hash` (string keys, no `$schema`);
    # - `default_name => String, nil` (the component name, when the schema knows it);
    # - `identity => Object` (what equal components are deduplicated by).
    #
    # Optional methods (`for_input`, `for_output`, `serialize`, `model_fields`) refine this; see
    # {ModelAdapter}. A third-party adapter needs none of them and never has to return model instances.
    #
    # Adapters are built once, when the app is built.
    module Schema
      # One validation problem.
      #
      # @!attribute [r] type
      #   @return [String] validation error code, such as "missing" or "int_parsing"
      # @!attribute [r] path
      #   @return [Array<Symbol, Integer>]
      # @!attribute [r] ctx
      #   @return [Hash, nil] context for a failed constraint, such as its allowed limits
      Issue = Data.define(:type, :path, :message, :input, :ctx) do
        def initialize(type:, path:, message:, input:, ctx: nil) = super
      end

      # @!attribute [r] value
      #   @return [Object] the validated value (meaningful only on success)
      # @!attribute [r] issues
      #   @return [Array<Issue>]
      Result = Data.define(:value, :issues) do
        def success? = issues.empty?
      end

      @lock = Mutex.new
      @adapters = {}.freeze

      class << self
        # @return [Hash{Module => Class}] schema class => adapter class (frozen; replaced on register)
        attr_reader :adapters

        # Registers an adapter for schemas that are (or are instances of) `klass`. Apps built
        # afterwards use it; apps already built keep the adapters they compiled.
        # @return [void]
        def register(klass, adapter)
          @lock.synchronize { @adapters = @adapters.merge(klass => adapter).freeze }
        end

        # @return [Object, nil] an adapter instance for `schema`, or nil if none is registered
        def build(schema)
          key = schema.is_a?(Module) ? schema : schema.class
          key.ancestors.each do |mod|
            adapter = @adapters[mod]
            return adapter.new(schema) if adapter&.handles?(schema)
          end
          nil
        end

        # Digs `path` in raw (string- or symbol-keyed) input.
        # @api private
        def dig(input, path)
          path.reduce(input) do |node, key|
            case node
            when Hash then node.key?(key.to_s) ? node[key.to_s] : node[key]
            when Array then key.is_a?(Integer) ? node[key] : nil
            end
          end
        end
      end
    end
  end
end
