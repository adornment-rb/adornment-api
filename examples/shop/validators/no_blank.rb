# frozen_string_literal: true

module Shop
  # A validation plugin (App[validators: [NoBlank]]): for every String value parameter (path,
  # query, header, cookie, form), "   " is a 422 `blank`. It runs after the parameter's own checks.
  module NoBlank
    def self.compile(parameter)
      return nil unless parameter.type == String

      lambda do |value|
        next nil unless value.is_a?(String) && value.strip.empty?

        [Adornment::API::Schema::Issue.new(type: "blank", path: [], message: "must not be blank", input: value)]
      end
    end
  end
end
