# frozen_string_literal: true

module Adornment
  module API
    class Compiler
      # The value parameters' casters, one per distinct validation: parameters that validate alike
      # (`id: Path[Integer]` in 200 endpoints) share one `Model::TypeAdapter`, so building an app
      # compiles one model class for them instead of one each. One instance per app build (the
      # {Compiler}'s): nothing is shared across apps, so nothing needs a lock.
      #
      # The key holds only what the adapter validates with: the type, the constraints and the
      # default (a default factory by identity). The wire name (`alias:`), embedding and the
      # documentation options are not part of it; the runtime reads those from each parameter.
      class Adapters
        # The default of a parameter without `default:`.
        NO_DEFAULT = Object.new.freeze
        # A default factory, compared by identity (two lambdas are two factories).
        Factory = Data.define(:id)
        # What a parameter's adapter is built from, compared by value.
        Key = Data.define(:type, :constraints, :default, :casing)
        # One adapter, or the error building it, and every declaration that uses it.
        Entry = Struct.new(:caster, :error, :locations)

        class << self
          # @param field [Parameter] a value parameter (an adornment-model Field)
          # @param casing [Symbol, nil] the casing of a JSON body
          # @return [Key]
          def key(field, casing = nil)
            default = if !field.default? then NO_DEFAULT
                      elsif field.factory? then Factory.new(id: field.default.__id__)
                      else field.default
                      end
            Key.new(type: field.type, constraints: field.constraints, default: default, casing: casing)
          end
        end

        # @return [Symbol, nil] `App[casing:]`: the casing of JSON bodies and responses
        attr_reader :casing

        # @param casing [Symbol, nil] `App[casing:]`
        def initialize(casing: nil)
          @entries = {}
          @casing = casing
        end

        # @param field [Parameter]
        # @param location [String] the declaration ("ItemsEndpoint#show id"), for problems
        # @param casing [Symbol, nil] the casing of a JSON body
        # @return [Caster, nil] nil when the adapter cannot be built (see {#problems})
        def caster(field, location, casing = nil)
          entry = @entries[self.class.key(field, casing)] ||= build(field, casing)
          entry.locations << location
          entry.caster
        end

        # @return [Array<String>] one problem per adapter that could not be built, naming every
        #   declaration that uses it
        def problems
          @entries.each_value.filter_map do |entry|
            "#{entry.locations.join(', ')}: #{entry.error.message}" if entry.error
          end
        end

        # @return [Integer] the adapters built (the distinct validations)
        def size = @entries.size

        private

        def build(field, casing)
          Entry.new(Caster.new(field, casing: casing), nil, [])
        rescue Model::DefinitionError => e
          Entry.new(nil, e, [])
        end
      end
    end
  end
end
