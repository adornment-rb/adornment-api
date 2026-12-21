# frozen_string_literal: true

# Loaded by openapi_spec: every marker kind for the OpenAPI snapshot,
# with parameter models, embedded bodies, a multipart form with files, and a dependency that
# declares Query parameters.
module ParametersFixture
  class NoteIn
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :text

    Field List[String], default: []
    attr_reader :tags
  end

  class MetaIn
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :source
  end

  class FiltersIn
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil
    attr_reader :q

    Field Optional[Integer], default: nil
    attr_reader :limit
  end

  class TraceHeaders
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :x_request_id

    Field Optional[Integer], default: nil
    attr_reader :x_span
  end

  class PrefsCookies
    include Adornment::Model[extra: :forbid]

    Field Optional[String], default: nil
    attr_reader :theme
  end

  class CoverMeta
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :title

    Field Boolean
    attr_reader :public
  end

  class NoteOut
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :text
  end

  class HealthOut
    include Adornment::Model[extra: :forbid]

    Field Boolean
    attr_reader :ok
  end

  # A dependency: its constructor's parameters are documented on every operation that uses it.
  class Pagination
    include Adornment::API::Deps[]

    attr_reader :page, :size

    Params page: Query[Integer, default: 1, ge: 1],
           size: Query[Integer, default: 20, le: 100, description: "Items per page"]
    def initialize(page:, size:)
      @page = page
      @size = size
    end
  end

  class NotesEndpoint
    include Adornment::API::Endpoint

    Get "/boards/{board_id}/notes"
    Output [NoteOut]
    Params board_id: Path[Integer, ge: 1, title: "Board", description: "The board"],
           filters: Query[FiltersIn],
           ids: Query[List[Integer], default: [], max_items: 5],
           word: Query[Optional[String], default: nil, min_length: 2, pattern: /\A[a-z]+\z/, examples: ["lamp"], deprecated: true],
           internal: Query[Optional[String], default: nil, include_in_schema: false],
           user_agent: Header[Optional[String], default: nil],
           trace: Header[String, alias: "X-Trace-Id", default: "-"],
           legacy_key: Header[Optional[String], alias: "legacy_key", default: nil],
           tracing: Header[TraceHeaders],
           locale: Cookie[String, default: "en"],
           prefs: Cookie[PrefsCookies],
           pages: Dep[Pagination],
           request: Request,
           response: Response
    def index(board_id:, filters:, ids:, word:, internal:, user_agent:, trace:, legacy_key:, tracing:, locale:, prefs:, pages:, request:, response:) = []

    Post "/boards/{board_id}/notes"
    Output NoteOut, status: 201
    Params board_id: Path[Integer],
           note: Body[NoteIn],
           meta: Body[MetaIn],
           priority: Body[Integer, default: 0]
    def create(board_id:, note:, meta:, priority:) = {}

    Put "/boards/{board_id}/title"
    Output NoteOut
    Params board_id: Path[Integer], title: Body[String, embed: true, max_length: 80]
    def rename(board_id:, title:) = {}

    Put "/boards/{board_id}/cover"
    Output NoteOut
    Params board_id: Path[Integer],
           image: Upload[description: "The cover"],
           extras: Upload[List[UploadFile], default: nil],
           meta: Form[CoverMeta],
           caption: Form[String, default: ""]
    def cover(board_id:, image:, extras:, meta:, caption:) = {}

    Post "/login"
    Output nil, status: 204
    Params username: Form[String], password: Form[String, alias: "pass", min_length: 8]
    def login(username:, password:) = nil

    Get "/health"
    Output HealthOut
    def health = { ok: true }
  end

  class App < Adornment::API::App[info: { title: "Parameters", version: "1" }]
    mount NotesEndpoint
  end
end
