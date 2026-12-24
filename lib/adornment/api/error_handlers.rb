# frozen_string_literal: true

module Adornment
  module API
    # `ExceptionHandler(ExceptionType, ReturnType)` (or `[ReturnTypes]`) above a method of an
    # {ErrorHandlers} class: the method answers `ExceptionType` (and its subclasses) with one of the
    # declared {HTTPError}s, for mappings that need logic or the request (`from` needs neither).
    # The declared return types are what `Raises ExceptionType` documents; the method body is
    # never read. Checked where it is written: the types, and the method's parameters, `(exc)` or
    # `(exc, request)`.
    class ExceptionHandler
      include Adornment::Annotation[]

      # @return [Module] the exception class it handles
      attr_reader :exception
      # @return [Class, Array<Class>] the HTTPError class(es) the method returns (or raises)
      attr_reader :returns

      def initialize(exception, returns)
        @exception = exception
        @returns = returns
      end

      # @return [Array<Class>]
      def return_types = Array(returns)

      # @param site [Adornment::Core::Site]
      def validate(site)
        raise ArgumentError, "ExceptionHandler goes in a class that includes Adornment::API::ErrorHandlers" unless site.owner.include?(ErrorHandlers)
        raise ArgumentError, "ExceptionHandler takes an exception class first, got #{exception.inspect}" unless exception.is_a?(Module)

        problem = ErrorSettings.mapping_problem(exception)
        raise ArgumentError, "ExceptionHandler: #{problem}" if problem

        others = return_types.reject { |type| type.is_a?(Class) && type < HTTPError }
        if return_types.empty? || !others.empty?
          raise ArgumentError, "ExceptionHandler declares #{others.empty? ? 'no return type' : others.map(&:inspect).join(', ')}, " \
                               "which is not an Adornment::API::HTTPError (no status or code to render or document)"
        end
        return if [1, 2].include?(site.method.arity)

        raise ArgumentError, "expected (exc) or (exc, request), got #{site.method.parameters.inspect}"
      end
    end

    # Makes a class an error handler class: enables `ExceptionHandler` above its methods. Each
    # app built afterwards creates one instance (`new` without arguments) and calls its handlers
    # for the exceptions they declare, so a handler keeps no per-request state.
    #
    #   class AppErrorHandlers
    #     include Adornment::API::ErrorHandlers
    #
    #     ExceptionHandler(Billing::RateLimited, TooManyRequests)
    #     def rate_limited(exc, request)
    #       TooManyRequests.new(limit: exc.limit).with_headers("Retry-After" => exc.retry_in)
    #     end
    #   end
    module ErrorHandlers
      def self.included(base)
        super
        raise ArgumentError, "include Adornment::API::ErrorHandlers in a class, not in #{base.inspect}" unless base.is_a?(Class)

        base.include(Adornment[ExceptionHandler])
      end
    end
  end
end
