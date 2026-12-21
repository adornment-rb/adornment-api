# frozen_string_literal: true

module Shop
  # Failed sign-ins per client address: after MAX_FAILURES the sign-in operations answer 429
  # until one succeeds (a real app would let the count expire).
  class LoginThrottle
    include Adornment::API::Deps[]

    MAX_FAILURES = 5
    RETRY_AFTER = 60

    Raises TooManyAttemptsError
    Params request: Request
    def initialize(request:)
      @store = Store.instance
      @client = request.ip || "unknown"
      return if @store.failed_logins[@client] < MAX_FAILURES

      raise TooManyAttemptsError.new.with_headers("Retry-After" => RETRY_AFTER)
    end

    def failed! = @store.synchronize { @store.failed_logins[@client] += 1 }

    def succeeded! = @store.synchronize { @store.failed_logins.delete(@client) }
  end
end
