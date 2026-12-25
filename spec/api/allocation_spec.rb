# frozen_string_literal: true

# The success path pays nothing for error handling: allocation counts per request, per Ruby and
# Rack major version, capped at the recorded baseline.
module AllocationSpec
  class PingOut
    include Adornment::Model[]

    Field(Adornment::API::Boolean)
    attr_reader :ok
  end

  class MissingError < Adornment::API::HTTPError[status: 404]; end

  class ItemOut
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field List[String]
    attr_reader :tags
  end

  class DimsIn
    include Adornment::Model[]

    Field Integer
    attr_reader :w
  end

  class ItemIn
    include Adornment::Model[]

    Field String
    attr_reader :name

    Field DimsIn
    attr_reader :dims
  end

  class Repo
    def find(id) = { id: id, tags: %w[a b] }
  end

  class Service
    include Adornment::API::Deps[]

    Params repo: Dep[Repo]
    def initialize(repo:) = (@repo = repo)
  end

  class PingEndpoint
    include Adornment::API::Endpoint

    Get "/ping"
    Output PingOut
    def ping = { ok: true }

    Get "/missing"
    Output PingOut
    Raises MissingError
    def missing = raise(MissingError)

    Get "/items/{id}"
    Output ItemOut
    Params id: Path[Integer], repo: Dep[Repo]
    def show(id:, repo:) = repo.find(id)

    Get "/search"
    Output ItemOut
    Params q: Query[Optional[String], default: nil], limit: Query[Integer, default: 10, le: 100], tags: Query[List[String], default: []]
    def search(q:, limit:, tags:) = { id: limit, tags: q ? [q, *tags] : tags }

    Get "/service"
    Output PingOut
    Params service: Dep[Service]
    def service(service:) = { ok: !service.nil? }

    Post "/items"
    Output ItemOut, status: 201
    Params item: Body[ItemIn]
    def create(item:) = { id: item.dims.w, tags: [item.name] }
  end

  RSpec.describe "request allocations" do
    # [Ruby major.minor, Rack major] => objects per request (median), by case:
    # - a successful GET /ping: 7 (the endpoint instance, its output Hash, its dump (the model
    #   reads and writes it in one pass: no copy, no model instance), the JSON, the response Array
    #   and headers, the body Array);
    # - the router's 404 and 405: the router's own path segments and lists, plus 2 for the
    #   response (its Array and a copy of the headers rendered at build time; Rack requires both
    #   unfrozen);
    # - a declared error raised by the action: the exception and its backtrace, its headers and
    #   body (no ErrorContext, no header work for an error without headers, no derived code), and
    #   the plain engine's field-values Array (one more than codegen);
    # - path_dep, query: value parameters valid as given build no model instance (Caster#try); a
    #   dependency reached once skips the request cache; the action is called without copying
    #   its keywords; a list of scalars in an output Hash is not copied before validation;
    # - dep_chain: a dependency of a dependency, both reached once;
    # - body, body_422: a JSON body model validated by the model itself (no Schema::Result or
    #   Issue); a 422's details read each error's input only when asked (the default renderer
    #   never does), name fields with interned Strings, and are not validated again when their
    #   error is built. Query parsing is Rack's: Rack 2's parser allocates more.
    BASELINE = {
      ["4.0", 3] => { ping: 7, router_404: 7, router_405: 12, declared_404: 12, path_dep: 17, query: 68, dep_chain: 12, body: 24,
                      body_422: 43 },
      ["4.0", 2] => { ping: 7, router_404: 7, router_405: 12, declared_404: 12, path_dep: 17, query: 81, dep_chain: 12, body: 24,
                      body_422: 43 }
    }.freeze
    VALID = '{"name":"lamp","dims":{"w":2}}'
    INVALID = '{"name":1,"dims":{"w":"x"},"extra":[1,2,3]}'
    CASES = { ping: ["GET", "/ping", 200], router_404: ["GET", "/nope", 404], router_405: ["POST", "/ping", 405],
              declared_404: ["GET", "/missing", 404], path_dep: ["GET", "/items/3", 200],
              query: ["GET", "/search?q=x&limit=5&tags=a&tags=b", 200], dep_chain: ["GET", "/service", 200],
              body: ["POST", "/items", 201, VALID], body_422: ["POST", "/items", 422, INVALID] }.freeze

    def allocations(app, method, path, status, body = nil)
      options = body ? { method: method, input: body, "CONTENT_TYPE" => "application/json" } : { method: method }
      env = Rack::MockRequest.env_for(path, options)
      fresh = -> { env.dup.tap { |copy| copy["rack.input"] = StringIO.new(body) if body } }
      3.times { app.call(fresh.call) }
      counts = Array.new(50) do
        copy = fresh.call
        GC.disable
        before = GC.stat(:total_allocated_objects)
        answered, = app.call(copy)
        allocated = GC.stat(:total_allocated_objects) - before
        GC.enable
        expect(answered).to eq(status)
        allocated
      end
      counts.sort[25]
    end

    CASES.each do |name, (method, path, status, body)|
      it "allocates no more objects than recorded for #{name} (#{method} #{path})" do
        key = [RUBY_VERSION[/\A\d+\.\d+/], Rack.release.to_i]
        skip "no recorded baseline for Ruby #{key[0]}, Rack #{key[1]}" unless BASELINE.key?(key)

        app = Class.new(R::App[strict: false, openapi_url: nil]) { mount PingEndpoint }.new
        # At most the baseline: newer dependencies may allocate less (Rack 3.2.9 parses this query
        # string with 5 fewer objects than 3.2.7, which recorded it), never more.
        expect(allocations(app, method, path, status, body)).to be <= BASELINE.fetch(key).fetch(name)
      end
    end
  end
end
