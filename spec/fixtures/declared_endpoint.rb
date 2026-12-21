# frozen_string_literal: true

# Loaded by parameters_spec: a keyword class body, where the markers resolve through Endpoint. The
# Ruby defaults differ from the annotation defaults on purpose: HTTP uses the annotation's, a
# direct Ruby call uses Ruby's.
class DeclaredOut
  include Adornment::Model[extra: :forbid]

  Field Any
  attr_reader :got
end

class DeclaredEndpoint
  include Adornment::API::Endpoint

  Get "/items/{id}"
  Output DeclaredOut
  Params id: Path[Integer],
         verbose: Query[Boolean, default: false],
         page: Query[Integer]
  def show(id: 0, verbose: true, page: 99) = { got: [id, verbose, page] }
end
