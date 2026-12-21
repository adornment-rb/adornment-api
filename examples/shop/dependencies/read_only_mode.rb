# frozen_string_literal: true

module Shop
  # Runs before every operation (App[dependencies: [ReadOnlyMode]]); its value is discarded. While
  # an admin has the shop in read-only mode, writes answer 503: reading, signing in and /admin
  # still work.
  class ReadOnlyMode
    include Adornment::API::Deps[]

    SAFE_METHODS = %w[GET HEAD OPTIONS].freeze
    RETRY_AFTER = 120

    Raises ServiceUnavailableError
    Params request: Request
    def initialize(request:)
      return unless Store.instance.read_only
      return if SAFE_METHODS.include?(request.request_method) || request.path_info.start_with?("/admin", "/auth")

      raise ServiceUnavailableError.new.with_detail("The shop is read-only for maintenance")
                                   .with_headers("Retry-After" => RETRY_AFTER)
    end
  end
end
