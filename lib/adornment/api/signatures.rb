# frozen_string_literal: true

module Adornment
  module API
    # A method's signature does not match its `Params`: a parameter that is not a keyword, an
    # undeclared keyword (also one with a Ruby default), or a declared name the method does not take.
    class SignatureError < Error; end

    # `Params` against Ruby signatures, with reflection only (`Method#parameters` and adornment-core's
    # reflection API): never source files, never signature defaults.
    #
    # - When `Params` attaches, {Params#validate} checks the new method's signature with {problems}
    #   (adornment-core's attachment-time validation raises at the `def`).
    # - When an app is built, {read} reads the declared parameters of actions and constructors and
    #   re-checks them (an unannotated redefinition keeps the old annotations); a method with keyword
    #   parameters but no `Params` is a problem there (the declaration-coverage check).
    # @api private
    module Signatures
      KEYWORDS = %i[key keyreq].freeze
      KIND_NAMES = { req: "positional", opt: "optional positional", rest: "positional rest", keyrest: "keyword rest",
                     block: "block" }.freeze
      EMPTY = {}.freeze

      # One declared parameter: its keyword, its kind in the signature (`:keyreq`/`:key`, which only
      # says whether Ruby has a default: requiredness comes from the marker) and its marker.
      Declared = Data.define(:name, :kind, :annotation)

      # @!attribute [r] parameters
      #   @return [Hash{Array(Module, Symbol) => Array<Declared>}] methods with problems are absent
      Report = Data.define(:parameters, :problems)

      class << self
        # @param signature [Array<Array(Symbol, Symbol)>] `Method#parameters`
        # @param params [Params, nil]
        # @return [Array<String>]
        def problems(signature, params)
          problems = []
          unsupported = signature.reject { |kind, _| KEYWORDS.include?(kind) || kind == :nokey }
          unless unsupported.empty?
            described = unsupported.map { |kind, n| "#{KIND_NAMES.fetch(kind, kind.to_s)} parameter #{n || '(anonymous)'}" }
            problems << "only keyword parameters can be declared; got #{described.join(', ')}"
          end
          keywords = signature.filter_map { |kind, n| n if KEYWORDS.include?(kind) }
          if params.nil?
            problems << "its keyword parameters #{list(keywords)} have no Params declaration" unless keywords.empty?
            return problems
          end

          missing = keywords - params.names
          extra = params.names - keywords
          problems << "keyword(s) #{list(missing)} not declared in Params" unless missing.empty?
          problems << "Params declares #{list(extra)}, which the method does not take as keywords" unless extra.empty?
          problems
        end

        # Reads the declared parameters of each method, in declaration order. A method without
        # parameters needs no `Params` (`Object#initialize` included).
        # @param methods [Array<Array(Module, Symbol), Array(Module, Symbol, String)>] owner, name, label
        # @return [Report]
        def read(methods)
          problems = []
          parameters = {}
          methods.each do |owner, name, label|
            label ||= label(owner, name)
            unless owner.method_defined?(name) || owner.private_method_defined?(name)
              problems << "#{label}: is not defined"
              next
            end

            signature = owner.instance_method(name).parameters
            params = owner.respond_to?(:annotation) ? owner.annotation(name, Params) : nil # strict: the resolved method
            found = problems(signature, params)
            unless found.empty?
              problems.concat(found.map { |problem| "#{label}: #{problem}" })
              next
            end

            kinds = signature.to_h { |kind, n| [n, kind] }
            parameters[[owner, name]] = (params&.parameters || EMPTY).map do |n, annotation|
              Declared.new(name: n, kind: kinds.fetch(n), annotation: annotation)
            end.freeze
          end
          Report.new(parameters: parameters.freeze, problems: problems.freeze)
        end

        private

        def label(owner, name) = "#{owner.name || owner.inspect}##{name}"

        def list(names) = names.map { |n| "#{n}:" }.join(", ")
      end
    end
  end
end
