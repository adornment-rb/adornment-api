# frozen_string_literal: true

# Loaded by parameters_spec. Keyword defaults are ordinary Ruby defaults: without `Params` the
# action fails the declaration-coverage check when the app is built, and nothing evaluates them.
class KeywordDefaultsEndpoint
  include Adornment::API::Endpoint

  Get "/items/{id}"
  Output nil
  def show(id: Path[Integer], page: Query[Integer, default: 1], trap: (raise "evaluated")) = nil
end
