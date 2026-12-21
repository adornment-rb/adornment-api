# frozen_string_literal: true

# The request benchmark app, written against `NS` (Adornment::API): endpoints, dependencies,
# schemes and schemas (models are adornment-model classes; ItemIn ignores unknown keys, as the
# Roda app does). Loaded by
# benchmarks/requests.rb after BenchSupport.load!. `limit:`'s `le: 100` is enforced by its Field
# (adornment-model), as the Roda app enforces it inline.

module BenchApps
  Sec = NS::Security

  class PingOut
    include Adornment::Model[extra: :forbid]

    Field Boolean
    attr_reader :ok
  end

  class ItemOut
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name

    Field Float
    attr_reader :price

    Field List[String]
    attr_reader :tags
  end

  class DimsIn
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :w

    Field Integer
    attr_reader :h
  end

  class ItemIn
    include Adornment::Model[]

    Field String
    attr_reader :name

    Field Float
    attr_reader :price

    Field List[String], default: []
    attr_reader :tags

    Field DimsIn
    attr_reader :dims

    Field Optional[String], default: nil
    attr_reader :note
  end

  class SearchOut
    include Adornment::Model[extra: :forbid]

    Field List[ItemOut]
    attr_reader :items

    Field Integer
    attr_reader :total

    Field Optional[String]
    attr_reader :trace

    Field String
    attr_reader :locale
  end

  class ServiceOut
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :office

    Field Integer
    attr_reader :service
  end

  class UserOut
    include Adornment::Model[extra: :forbid]

    Field String
    attr_reader :name

    Field List[String]
    attr_reader :scopes
  end

  OAUTH2 = Sec::OAuth2PasswordBearer.new(token_url: "/token")
  KEY = Sec::APIKeyHeader.new(name: "X-Key")
  ITEMS = Array.new(10) { |i| { id: i + 1, name: "item#{i + 1}", price: (i + 1) * 1.5, tags: %w[a b] }.freeze }.freeze
  TOKENS = { "good" => "ann" }.freeze

  class NotFound < NS::HTTPError
    status 404
  end

  class Repo
    def find(id) = ITEMS.find { |item| item[:id] == id } || raise(NotFound)
    def search(q, limit) = ITEMS.select { |item| q.nil? || item[:name].include?(q) }.first(limit)
  end

  class CurrentUser
    include NS::Deps[]

    attr_reader :name

    Params token: Security[OAUTH2], repo: Dep[Repo]
    def initialize(token:, repo:)
      @repo = repo
      @name = TOKENS.fetch(token)
    end
  end

  class ScopedUser
    include NS::Deps[]

    attr_reader :name, :scopes

    Params token: Security[OAUTH2], security_scopes: SecurityScopes
    def initialize(token:, security_scopes:)
      @name = TOKENS.fetch(token)
      @scopes = security_scopes.scopes
    end
  end

  class Audit
    include NS::Deps[]

    Params key: Security[KEY]
    def initialize(key:) = (@key = key)
  end

  class ItemsEndpoint
    include NS::Endpoint

    Get "/ping"
    Output PingOut
    def ping = { ok: true }

    Get "/items/{id}"
    Output ItemOut
    Raises NotFound
    Params id: Path[Integer], repo: Dep[Repo]
    def show(id:, repo:) = repo.find(id)

    Get "/search"
    Output SearchOut
    Params q: Query[Optional[String], default: nil],
           limit: Query[Integer, default: 10, le: 100],
           tags: Query[List[String], default: []],
           trace: Header[Optional[String], alias: "X-Trace", default: nil],
           locale: Cookie[String, default: "en"],
           repo: Dep[Repo]
    def search(q:, limit:, tags:, trace:, locale:, repo:)
      items = repo.search(q, limit).select { |item| tags.empty? || tags.intersect?(item[:tags]) }
      { items: items, total: items.size, trace: trace, locale: locale }
    end

    Post "/items"
    Output ItemOut, status: 201
    Params item: Body[ItemIn]
    # item is an ItemIn
    def create(item:) = { id: 11, name: item.name, price: item.price, tags: item.tags }

    Get "/me"
    Output UserOut
    Params user: Dep[CurrentUser]
    def me(user:) = { name: user.name, scopes: [] }

    Get "/scoped"
    Operation dependencies: [Audit]
    Output UserOut
    Params user: Security[ScopedUser, scopes: %w[me items]]
    def scoped(user:) = { name: user.name, scopes: user.scopes }
  end

  class OfficesEndpoint
    include NS::Endpoint

    Get "/service-name/offices/{office_id}/services/{service_id}"
    Output ServiceOut
    Params office_id: Path[Integer], service_id: Path[Integer]
    def service(office_id:, service_id:) = { office: office_id, service: service_id }
  end

  # 50 more resources, one endpoint class each, so routing works on a realistic table.
  FILLERS = Array.new(50) do |i|
    Class.new do
      include NS::Endpoint

      BenchApps.const_set(:"Filler#{i}Endpoint", self)

      Get "/filler#{i}/{id}"
      Output PingOut
      Params id: NS::Parameters::Path[Integer] # a block body: constants resolve lexically
      def show(id:) = { ok: id.positive? }
    end
  end

  APP = Class.new(NS::App[docs_url: nil, strict: false]) do
    mount ItemsEndpoint, OfficesEndpoint, *FILLERS
  end.new
end
