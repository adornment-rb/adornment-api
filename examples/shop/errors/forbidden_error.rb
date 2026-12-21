# frozen_string_literal: true

module Shop
  class ForbiddenError < Adornment::API::HTTPError
    status 403
  end
end
