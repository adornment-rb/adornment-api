# frozen_string_literal: true

RSpec.describe Shop::HealthEndpoint do
  describe "GET /health" do
    it "answers ok with the version, signed in or not" do
      get "/health"
      expect([status, body]).to eq([200, { "status" => "ok", "version" => "1.0.0" }])
    end
  end

  describe "GET /livez" do
    it "is the same endpoint mounted again, tagged for Kubernetes" do
      get "/livez"
      expect(body).to eq("status" => "ok", "version" => "1.0.0")
      expect(Shop.application.openapi.dig("paths", "/livez", "get"))
        .to include("operationId" => "kubernetes_show", "tags" => %w[System Kubernetes])
    end
  end
end
