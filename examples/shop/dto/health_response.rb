# frozen_string_literal: true

module Shop
  # GET /health
  class HealthResponse
    include Adornment::Model[description: "What a load balancer asks for."]

    Field String, examples: ["ok"]
    attr_reader :status

    Field String, deprecated: true, description: "Read `info.version` of /openapi.json instead"
    attr_reader :version
  end
end
