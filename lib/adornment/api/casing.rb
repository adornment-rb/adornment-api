# frozen_string_literal: true

module Adornment
  module API
    # Key casing of JSON bodies: `App[casing: :camel]` for the whole app, `Output Schema, casing:`,
    # `Body[Schema, casing:]` and `Query[Schema, casing:]` for one place (`:declared` there undoes
    # the app's; JSON:API documents take the casing of their `Output` or `Body`). Model classes
    # keep their Ruby names; the casing is where they are put on the wire, and adornment-model
    # compiles each one used
    # ({Adornment::Model::Casing}, `UserIn.cased(:camel)`) when the app is built.
    #
    # A casing renames, between the wire and Ruby:
    # - model fields: `created_at` is written and read as `createdAt` (`:camel`), `CreatedAt`
    #   (`:pascal`), `created-at` (`:kebab`) or `created_at` (`:snake`). A field with its own
    #   `key:` keeps it. A request that uses the Ruby name of a renamed field (`created_at` under
    #   `:camel`) sends an undeclared key.
    # - map keys (`Map[String, Address]`): written in the casing (`home_office` as `homeOffice`)
    #   and read back into snake_case. Two keys that are one once read are a `duplicate_key` 422;
    #   two that are one once written are a {ResponseValidationError} (a 500). Integer keys are
    #   kept.
    #
    # Values inside `Any` are data and keep their keys (a model instance there is written in the
    # casing). Validation errors locate the input as it was sent. OpenAPI documents each casing:
    # renamed properties, and a `propertyNames` pattern (or a renamed `enum`) for map keys.
    #
    # Words are split at `_`, `-` and case changes (`HTTPServer` is `http`, `server`); digits
    # stay with the word before them, so `line_1` and `line1` are both `line1` in camelCase. Two
    # fields of one class that a casing names alike are a definition problem.
    module Casing
      # The casings, and `:declared` (the names as declared: no renaming).
      STYLES = Model::Casing::STYLES

      # The pattern each casing's map keys match (documented as `propertyNames`).
      PATTERNS = Model::Casing::PATTERNS

      class << self
        # @param name [String, Symbol]
        # @param casing [Symbol] one of {STYLES} but `:declared`
        # @return [String]
        def convert(name, casing) = Model::Casing.convert(name, casing)

        # @return [String, nil] a problem with a `casing:` value, or nil
        def problem(value) = Model::Casing.problem(value)

        # @param value [Symbol, nil] `casing:` as given (nil: not given)
        # @param default [Symbol, nil] the app's
        # @return [Symbol, nil] the casing that applies (nil: the declared names)
        def resolve(value, default)
          return default if value.nil?

          value == :declared ? nil : value
        end
      end
    end
  end
end
