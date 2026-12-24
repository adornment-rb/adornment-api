# frozen_string_literal: true

module Shop
  # 422 for a link a request document may not make. `source:` points at it: the JSON:API error
  # renderer shows it as {"pointer": "/data/relationships/accessories/data/0"}.
  class InvalidRelationshipError < Adornment::API::HTTPError[
    status: 422, code: "invalid_relationship", description: "An item is its own accessory, or a variant is listed twice"
  ]
    Field String, examples: ["accessories"]
    attr_reader :relationship

    from(InvalidLink) { |e| { relationship: e.relationship.to_s, detail: e.message, source: [:item, e.relationship, e.index].compact } }
  end
end
