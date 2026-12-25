# frozen_string_literal: true

module Shop
  # Mounted twice (shop_app.rb): at /health for load balancers and at /livez for Kubernetes.
  class HealthEndpoint
    include Adornment::API::Endpoint[prefix: "/health", tags: ["System"]]

    Get "/"
    Operation summary: "Health check", description: "Public."
    Output HealthResponse, description: "The shop is up"
    def show = { status: "ok", version: VERSION }
  end
end
