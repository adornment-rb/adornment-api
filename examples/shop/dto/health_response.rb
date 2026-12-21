# frozen_string_literal: true

module Shop
  # GET /health
  class HealthResponse
    include Adornment::Model[]

    Field String
    attr_reader :status

    Field String
    attr_reader :version
  end
end
