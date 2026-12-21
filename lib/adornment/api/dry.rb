# frozen_string_literal: true

# Optional dry-rb integration: `require "adornment/api/dry"` (needs the dry-schema and
# dry-validation gems) to use `Dry::Validation::Contract`s and `Dry::Schema` processors as
# `Output` schemas. Parameters are adornment-model Fields and error bodies adornment-model
# classes, so neither takes a dry-rb schema. adornment-api itself does not depend on dry-rb. The
# adapters are built once per schema, when the app is built.
require "dry/schema"
require "dry/validation"
require "adornment/api"

Dry::Schema.load_extensions(:json_schema)

module Adornment
  module API
    # The dry-schema and dry-validation adapters (optional: `require "adornment/api/dry"`).
    module Schema
      # JSON Schema from dry-schema's `json_schema` extension, normalized for OpenAPI 3.1.
      # @api private
      module JSONSchema
        ANCHORS = { "\\A" => "^", "\\z" => "$", "\\Z" => "$" }.freeze

        class << self
          # @param processor [Dry::Schema::Processor]
          # @param label [String] for boot warnings
          # @return [Hash]
          def of(processor, label)
            normalize(raw(processor, label))
          end

          def raw(processor, label)
            processor.json_schema(loose: false)
          rescue Dry::Schema::JSONSchema::SchemaCompiler::UnknownConversionError => e
            Kernel.warn("adornment-api: #{label}: #{e.message.lines.first.strip} Documented without it (loose mode).")
            loose(processor, label)
          rescue StandardError => e
            fallback(label, e)
          end

          def loose(processor, label)
            processor.json_schema(loose: true)
          rescue StandardError => e
            fallback(label, e)
          end

          def fallback(label, error)
            Kernel.warn("adornment-api: #{label}: dry-schema could not describe this schema " \
                        "(#{error.class}: #{error.message.lines.first.strip}); documented as a plain object.")
            { type: "object" }
          end

          def normalize(value, key = nil)
            case value
            when Hash
              value.each_with_object({}) do |(k, v), out|
                next if k.to_s == "$schema"

                out[k.to_s] = normalize(v, k.to_s)
              end
            when Array then value.map { |v| normalize(v) }
            when Symbol then value.to_s
            when String then key == "pattern" ? value.gsub(/\\[AzZ]/, ANCHORS) : value
            else value
            end
          end
        end
      end

      # Adapts a `Dry::Schema::Processor` (`Dry::Schema.Params`, `Dry::Schema.JSON`).
      class DrySchemaAdapter
        # @return [Boolean]
        def self.handles?(schema) = schema.is_a?(Dry::Schema::Processor)

        # @return [Dry::Schema::Processor]
        attr_reader :processor

        def initialize(processor)
          @processor = processor
        end

        # @return [Result]
        def validate(input) = result(@processor.call(input), input)
        alias dump validate

        # @return [Hash]
        def json_schema(label = default_name || "schema")
          @json_schema ||= JSONSchema.of(@processor, label).freeze
        end

        # @return [nil] processors have no name of their own
        def default_name = nil

        # @return [Object] the object a component is named after
        def identity = @processor

        private

        def result(outcome, input)
          issues = outcome.errors.map { |message| issue(message, input) }
          Result.new(value: outcome.to_h, issues: issues.freeze)
        end

        def issue(message, input)
          path = message.path.compact
          predicate = message.respond_to?(:predicate) ? message.predicate : nil
          # The client's value, not dry's coerced one; for a missing key, the object it is missing from.
          raw = Schema.dig(input, predicate == :key? ? path[0...-1] : path)
          Issue.new(type: predicate ? predicate.to_s : "rule", path: path, message: message.text, input: raw)
        end
      end

      # Adapts a `Dry::Validation::Contract` class (instantiated once) or instance.
      class DryValidationAdapter < DrySchemaAdapter
        RULES_NOTE = "Also validated by contract rules."

        # @return [Boolean]
        def self.handles?(schema)
          schema.is_a?(Dry::Validation::Contract) || (schema.is_a?(Class) && schema < Dry::Validation::Contract)
        end

        def initialize(contract)
          @contract_class = contract.is_a?(Class) ? contract : contract.class
          @contract = contract.is_a?(Class) ? contract.new : contract
          super(@contract.schema)
        end

        # @return [Result]
        def validate(input) = result(@contract.call(input), input)
        alias dump validate

        # @return [Hash] the schema; properties checked by `rule` blocks get a description note
        def json_schema(label = default_name)
          @json_schema ||= begin
            schema = JSONSchema.of(@processor, label)
            ruled = @contract_class.rules.flat_map(&:keys).map { |k| (k.is_a?(Hash) ? k.keys.first : k).to_s }
            ruled.uniq.each do |key|
              property = schema.dig("properties", key) or next
              property["description"] = [property["description"], RULES_NOTE].compact.join(" ")
            end
            schema.freeze
          end
        end

        # @return [String, nil] the contract class name
        def default_name = @contract_class.name&.gsub("::", ".")

        # @return [Class]
        def identity = @contract_class
      end

      register(Dry::Schema::Processor, DrySchemaAdapter)
      register(Dry::Validation::Contract, DryValidationAdapter)
    end
  end
end
