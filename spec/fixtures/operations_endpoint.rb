# frozen_string_literal: true

# Loaded by openapi_spec: every routing, metadata and output feature (Phase 2) for the OpenAPI
# snapshot: Endpoint[prefix:, tags:, raises:], Route, Operation, repeatable Output with OneOf, nil,
# File and Redirect, App[info:, servers:, tag_docs:], and mount at:/tags:.
module OperationsFixture
  class ReportOut
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title
  end

  class JobOut
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :job_id
  end

  class CatOut
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :kind

    Field Integer
    attr_reader :meows
  end

  class DogOut
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :kind

    Field Boolean
    attr_reader :barks
  end

  class GoneError < Adornment::API::HTTPError
    status 410
  end

  class ReportsEndpoint
    include Adornment::API::Endpoint[prefix: "/reports", tags: ["Reports"], raises: [GoneError]]

    Get "/{id}"
    Operation summary: "Show a report", description: "One report by id.", id: "getReport", tags: ["Read"]
    Output ReportOut
    Params id: Path[Integer]
    def show(id:) = { id: id, title: "t" }

    Post "/"
    Operation summary: "Create a report, now or later"
    Output ReportOut, status: 201, headers: { "Location" => String }
    Output JobOut, status: 202
    def create = { id: 1, title: "t" }

    Get "/{id}/export.csv"
    Output File, type: "text/csv"
    Params id: Path[Integer]
    def export(id:) = "id\n#{id}\n"

    Get "/{id}/latest"
    Operation deprecated: true, extra: { "x-internal" => true }
    Output Redirect, status: 307
    Params id: Path[Integer]
    def latest(id:) = "/reports/#{id}"

    Route %i[put patch], "/{id}"
    Output nil, status: 204
    Params id: Path[Integer]
    def update(id:) = nil

    Get "/debug"
    Operation hidden: true
    Output ReportOut
    def debug = { id: 0, title: "debug" }
  end

  class PetsEndpoint
    include Adornment::API::Endpoint[prefix: "/pets"]

    Get "/{name}"
    Output OneOf[CatOut, DogOut]
    Params name: Path[String]
    def show(name:) = { kind: "cat", meows: 1 }
  end

  class App < Adornment::API::App[info: { title: "Operations", version: "2.0", description: "Phase 2 features" },
                                   servers: [{ url: "https://api.example.com", description: "production" }],
                                   tag_docs: { "Reports" => "Everything about reports", "Pets" => "Cats and dogs" }]
    mount ReportsEndpoint
    mount PetsEndpoint, at: "/v2/pets", tags: ["Pets"]
  end
end
