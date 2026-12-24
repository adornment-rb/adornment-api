# frozen_string_literal: true

module Shop
  # The API's errors (errors/) answer with their status and `{"code", "message", ...fields}`; `from`
  # maps a domain error (domain/) to one, so repositories raise plain Ruby exceptions.
  class NotFoundError < Adornment::API::HTTPError[status: 404, description: "Something the request names does not exist"]
    Field String, description: "What does not exist", examples: ["item"]
    attr_reader :resource

    from(RecordNotFound) { |e| { resource: e.resource, detail: e.message } }
  end
end
