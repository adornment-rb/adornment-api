# frozen_string_literal: true

module Adornment
  module API
    # Makes a class a dependency class whose constructor declares what it needs: enables `Params`
    # and `Raises` above `def initialize` and makes the markers of {Parameters} visible.
    #
    #   class CurrentUser
    #     include Adornment::API::Deps[]
    #
    #     Params request: Request, users: Dep[UserRepository]
    #     def initialize(request:, users:)
    #       @user = users.find(request.session["user_id"])
    #     end
    #   end
    #
    # A class whose constructor takes no arguments needs nothing: `Dep[SomeClass]` builds it with
    # `SomeClass.new`. The compiler reads `Raises` only from classes that include `Deps[]`. A bare
    # `include Adornment::API::Deps` raises.
    module Deps
      class << self
        # @return [Module] the module to include
        # @raise [ArgumentError] for any argument (Deps takes no options)
        def [](*args, **options)
          unless args.empty? && options.empty?
            given = [*args.map(&:inspect), *options.map { |k, v| "#{k}: #{v.inspect}" }].join(", ")
            raise ArgumentError, "Adornment::API::Deps[] takes no arguments, got #{given}"
          end

          Base
        end

        private

        def append_features(base)
          return super if base.equal?(Base)

          raise ArgumentError, "use include Adornment::API::Deps[], not bare Adornment::API::Deps"
        end

        def prepend_features(_base)
          raise ArgumentError, "use include Adornment::API::Deps[], not prepend"
        end

        def extend_object(_base)
          raise ArgumentError, "use include Adornment::API::Deps[], not extend"
        end
      end

      # The module `Deps[]` returns.
      # @api private
      module Base
        include Parameters

        def self.included(base)
          super
          raise ArgumentError, "include Adornment::API::Deps[] in a class, not in #{base.inspect}" unless base.is_a?(Class)

          base.include(Adornment[Raises, Params])
        end

        def self.inspect = "Adornment::API::Deps[]"

        singleton_class.alias_method :to_s, :inspect
      end
      Base.include(self)
      Base.freeze
    end
  end
end
