# frozen_string_literal: true

module Adornment
  module API
    # Response settings an action can change while returning its normal value, injected
    # with `Params response: Response`. Its status, headers and cookies are
    # merged into the final response. Built only when an action or dependency asks for it.
    class Response
      # @return [Integer]
      attr_reader :status
      # @return [Headers]
      attr_reader :headers

      # @api private
      def initialize(status, allowed)
        @status = status
        @allowed = allowed
        @headers = Headers.new
      end

      # @param code [Integer] one of the statuses declared with `Output`
      # @raise [ResponseValidationError] for any other status
      def status=(code)
        unless @allowed.include?(code)
          raise ResponseValidationError, "response.status = #{code.inspect} is not declared in Output (#{@allowed.join(', ')})"
        end

        @status = code
      end

      # @param value [String, Hash] a value, or Rack cookie options (`value:`, `path:`, ...)
      def set_cookie(name, value)
        ::Rack::Utils.set_cookie_header!(@headers, name.to_s, value)
      end

      # @param options [Hash] Rack cookie options (`path:`, `domain:`) matching the cookie to delete
      def delete_cookie(name, options = {})
        ::Rack::Utils.delete_cookie_header!(@headers, name.to_s, options)
      end
    end
  end
end
