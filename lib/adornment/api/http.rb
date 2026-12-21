# frozen_string_literal: true

module Adornment
  module API
    JSON_TYPE = "application/json"

    # Reason phrases pinned to RFC 9110 (Rack 3's table), so responses and the OpenAPI document are
    # the same on Rack 2, whose table differs for 413, 422 and 451 and has three extra codes.
    STATUS_REASONS = ::Rack::Utils::HTTP_STATUS_CODES
                     .merge(413 => "Content Too Large", 422 => "Unprocessable Content",
                            451 => "Unavailable For Legal Reasons")
                     .except(306, 509, 510).freeze

    # A Hash whose keys are stored lower-cased, so lookups are case-insensitive. It stands in for
    # `Rack::Headers`, which exists only in Rack 3: lower-case keys are what Rack 3 requires and
    # what Rack 2 accepts, and `Rack::Utils.set_cookie_header!` works with it on both.
    class Headers < Hash
      # @return [Headers] a copy of `hash` with lower-cased keys
      def self.from(hash) = new.merge!(hash)

      # Methods whose first argument is a header name, with the name lower-cased.
      %i[[] []= fetch key? has_key? include? member? delete store dig].each do |method|
        define_method(method) { |key, *rest, &block| super(key.to_s.downcase, *rest, &block) }
      end

      def merge!(*others)
        others.each { |other| other.each { |key, value| self[key] = value } }
        self
      end
      alias update merge!

      def merge(*others) = dup.merge!(*others)
    end
  end
end
