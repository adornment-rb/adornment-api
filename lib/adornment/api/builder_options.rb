# frozen_string_literal: true

module Adornment
  module API
    # Checks builder arguments (`Endpoint[...]`, `App[...]`, `mount`) against allow-lists of
    # rules. A rule returns the problem, or nil for a valid value.
    # @api private
    module BuilderOptions
      PREFIX = -> (v) { "must be a path like \"/items\" (a leading /, no trailing /)" unless v.is_a?(String) && v.match?(%r{\A/.*[^/]\z}) }
      TAGS = -> (v) { "must be an Array of Strings" unless v.is_a?(Array) && v.all?(String) }
      DEPENDENCIES = -> (v) { v.is_a?(Array) ? v.filter_map { |entry| Security.entry_problem(entry) }.first : "must be an Array" }

      class << self
        # @raise [ArgumentError] for an unknown key or an invalid value
        def check!(label, config, rules)
          unknown = config.keys - rules.keys
          unless unknown.empty?
            raise ArgumentError, "#{label}[...] got unknown key(s) #{unknown.map { |k| "#{k}:" }.join(', ')}; " \
                                 "allowed: #{rules.keys.map { |k| "#{k}:" }.join(', ')}"
          end
          config.each do |key, value|
            problem = rules.fetch(key).call(value)
            raise ArgumentError, "#{label}[...] #{key}: #{problem}, got #{value.inspect}" if problem
          end
        end
      end
    end
  end
end
