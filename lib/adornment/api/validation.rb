# frozen_string_literal: true

module Adornment
  module API
    # The validation plugin protocol. adornment-api owns extraction, structural errors and
    # dispatch; a value parameter is an adornment-model Field ({Parameter}), so its type coercion
    # and constraints (`ge:`, `max_length:`, `pattern:`, ...) are the model's, always enforced
    # ({Caster}). Model validation belongs to the model's schema adapter ({Schema}). Plugins listed
    # in `App[validators: [...]]` add checks of their own.
    #
    # A validator responds to `compile(parameter)`, called once per value parameter when the app is
    # built, with a {ParameterInfo}. It returns nil (nothing to check) or a callable that receives
    # the coerced value of each request and returns nil or an Array of {Schema::Issue}s (`path`
    # relative to the parameter, usually `[]`). The first validator that reports issues decides
    # the parameter's errors. Defaults supplied for absent values are never validated.
    #
    #   module NoBlank
    #     def self.compile(parameter)
    #       return nil unless parameter.type == String
    #
    #       lambda do |value|
    #         next nil unless value.strip.empty?
    #
    #         [Adornment::API::Schema::Issue.new(type: "blank", path: [], message: "must not be blank", input: value)]
    #       end
    #     end
    #   end
    #
    #   class MyApp < Adornment::API::App[validators: [NoBlank]]
    module Validation
      # What a validator's `compile` receives.
      #
      # @!attribute [r] name
      #   @return [Symbol] the keyword
      # @!attribute [r] kind
      #   @return [Symbol] :path, :query, :header, :cookie, :body or :form
      # @!attribute [r] wire
      #   @return [String, nil] its name on the wire (nil for a whole body)
      # @!attribute [r] type
      #   @return [Object] the declared type, `Optional[...]` unwrapped
      # @!attribute [r] nilable
      #   @return [Boolean]
      # @!attribute [r] options
      #   @return [Hash{Symbol => Object}] the parameter's options (`default:`, `alias:`, documentation)
      # @!attribute [r] owner
      #   @return [String] "ItemsEndpoint#index" or "Pagination#initialize", for messages
      ParameterInfo = Data.define(:name, :kind, :wire, :type, :nilable, :options, :owner)

      # Raised by a validator's `compile` for options it cannot enforce; reported as a registry
      # problem when the app is built.
      class Unsupported < Error; end
    end
  end
end
