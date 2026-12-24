# frozen_string_literal: true

module Adornment
  module API
    # The configuration of `Endpoint[...]`, kept out of {Endpoint} so its constants never reach
    # endpoint class bodies (constant lookup there searches every included module).
    # @api private
    module EndpointConfig
      # Class-wide configuration: `prefix:` (prepended to every route), `tags:` (added to every
      # operation), `raises:` (errors every action may raise, with its own `Raises`) and
      # `dependencies:` (built before every action, after the app's dependencies).
      Config = Data.define(:prefix, :tags, :raises, :dependencies)
      DEFAULTS = Config.new(prefix: nil, tags: [].freeze, raises: [].freeze, dependencies: [].freeze)

      RULES = {
        prefix: BuilderOptions::PREFIX,
        tags: BuilderOptions::TAGS,
        raises: -> (v) { "must be an Array of HTTPError classes" unless v.is_a?(Array) && v.all?(Class) },
        dependencies: BuilderOptions::DEPENDENCIES
      }.freeze

      # The module `Endpoint[...]` returns: including it includes {Endpoint} with a {Config}.
      class Builder < Module
        # @return [Config]
        attr_reader :config

        def initialize(config)
          super()
          @config = config
          freeze
        end

        def inspect = "Adornment::API::Endpoint[#{config.to_h.compact.reject { |_, v| v == [] }.map { |k, v| "#{k}: #{v.inspect}" }.join(', ')}]"

        private

        def included(base)
          super
          base.include(Endpoint)
        end
      end
    end

    # Makes a class an endpoint class: enables the method annotations `Get`/`Post`/.../`Route`/
    # `Operation`/`Output`/`Raises`/`Params` and makes the markers of {Parameters} visible. An action
    # reaches the request only through its injected keywords (`Request`, `Response`, `Dep[...]`,
    # ...).
    #
    #   class ItemsEndpoint
    #     include Adornment::API::Endpoint[prefix: "/items", tags: ["Items"], raises: [NotFoundError]]
    #
    #     Get "/{id}"
    #     Output ItemOut
    #     Params id: Path[Integer], items: Dep[ItemRepository]
    #     def show(id:, items:) = items.find!(id).to_h
    #   end
    #
    # `include Adornment::API::Endpoint` without arguments has no prefix, tags or shared errors.
    # The module defines no methods: endpoint instances carry no framework state. One instance is
    # built per request, so endpoint classes must not define `initialize`.
    module Endpoint
      # Constant lookup in endpoint class bodies finds these and, through {Parameters}, the
      # parameter annotations and {UploadFile}. Nothing else is defined here.
      AnyOf = API::AnyOf
      Redirect = API::Redirect
      JSONAPI = API::JSONAPI
      include Parameters

      class << self
        # @return [Module] a module to include, carrying the class-wide configuration
        # @raise [ArgumentError] for unknown keys and invalid values
        def [](**config)
          BuilderOptions.check!("Endpoint", config, EndpointConfig::RULES)
          EndpointConfig::Builder.new(EndpointConfig::DEFAULTS.with(**config.transform_values { |v| Adornment.immutable_copy(v) }))
        end

        # @return [Array<EndpointConfig::Config>] the configurations included in `klass` (one expected)
        def configs(klass) = klass.ancestors.grep(EndpointConfig::Builder).map(&:config)

        # @api private
        # The annotation types every endpoint class activates: the method annotations, `Params`
        # among them.
        def types = @types ||= [*VERB_TYPES.values, Route, Operation, Output, Raises, Params].freeze

        private

        def included(base)
          super
          raise ArgumentError, "include Adornment::API::Endpoint in a class, not in #{base.inspect}" unless base.is_a?(Class)

          base.include(Adornment[*types])
        end
      end
    end
  end
end
