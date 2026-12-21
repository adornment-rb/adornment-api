# frozen_string_literal: true

module Adornment
  module API
    # The parameter types are adornment-model's, so parameters and model fields share them.
    # Visible in endpoint and dependency classes through {Parameters}; elsewhere write
    # `Adornment::API::Optional` (or `Adornment::Model::Optional`).
    #
    # - `Boolean`: true/false values, `Query[Boolean]`.
    # - `Optional[T]`: a value of type T, or nil (an explicit JSON `null`). A `default: nil` does
    #   not make a type nullable: it only says what an absent value becomes.
    # - `List[T]`: a list, `Query[List[Integer]]`; `List[T, **item_constraints]` constrains each item.
    # - `Any`: every value, unchecked.
    #
    #   Params trace: Header[Optional[String], alias: "X-Trace-ID", default: nil]
    Boolean = Model::Boolean
    Optional = Model::Optional
    List = Model::List
    Any = Model::Any
  end
end
