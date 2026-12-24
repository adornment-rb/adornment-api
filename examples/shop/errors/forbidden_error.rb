# frozen_string_literal: true

module Shop
  class ForbiddenError < Adornment::API::HTTPError[status: 403, description: "Signed in, but this is for the item's owner or an admin"]; end
end
