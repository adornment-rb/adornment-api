# frozen_string_literal: true

module Shop
  # A JSON:API document whose data.id is not the resource the URL names (JSON:API: 409 Conflict).
  class IdMismatchError < Adornment::API::HTTPError[
    status: 409, title: "Id mismatch", description: "`data.id` is not the id the URL names"
  ]
  end
end
