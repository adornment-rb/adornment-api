# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module RequestSpec
  include Adornment::API::Parameters

  RSpec.describe "request and response inside endpoints" do
    it "passes a plain Rack::Request, whose body can still be read after the parameters were" do
      out = Models.build(v: ANY)
      klass = endpoint do
        Post "/r/{id}"
        Output out
        Params id: Path[Integer], note: Body[String], request: Request
        define_method(:inspect_request) do |id:, note:, request:|
          { v: {
            rack: request.instance_of?(Rack::Request), note: note,
            header: request.get_header("HTTP_X_TRACE"), cookies: request.cookies, params: request.GET,
            body: request.body.read, method: request.request_method, path: request.path_info, ip: request.ip
          } }
        end
      end
      env = { "HTTP_X_TRACE" => "abc", "HTTP_COOKIE" => "a=1", "REMOTE_ADDR" => "10.0.0.1" }
      body = body_of(request(build(klass), :post, "/r/5?q=1", env: env, json: '"hi"'))["v"]
      expect(body).to eq(
        "rack" => true, "note" => "hi", "header" => "abc", "cookies" => { "a" => "1" },
        "params" => { "q" => "1" }, "body" => '"hi"', "method" => "POST", "path" => "/r/5", "ip" => "10.0.0.1"
      )
    end

    it "sets and deletes cookies on the response" do
      klass = endpoint do
        Post "/c"
        Output nil, status: 204
        Params response: Response
        define_method(:cookies) do |response:|
          response.set_cookie("theme", { value: "dark", path: "/" })
          response.delete_cookie("old")
          nil
        end
      end
      cookies = response_cookies(request(build(klass), :post, "/c"))
      expect(cookies).to include("theme=dark; path=/", a_string_starting_with("old=; max-age=0"))
    end

    it "has no request, response or deps methods: parameters are the only way in" do
      expect(%i[request response deps].map { |name| R::Endpoint.method_defined?(name) || R::Endpoint.private_method_defined?(name) })
        .to eq([false, false, false])
      out = Models.build(v: ANY)
      klass = endpoint do
        Get "/x"
        Output out
        define_method(:x) { { v: request.path } }
      end
      errors = StringIO.new
      expect(request(build(klass), :get, "/x", env: { "rack.errors" => errors }).status).to eq(500)
      expect(errors.string).to include("NameError", "request")
    end

    it "exposes only AnyOf, Redirect, JSONAPI, the parameter annotations, the model types and UploadFile as constants to endpoint classes" do
      expect(R::Endpoint.constants).to contain_exactly(:AnyOf, :Redirect, :JSONAPI, :Path, :Query, :Header, :Cookie, :Body, :Form, :Upload, :Request,
                                                       :Response, :Dep, :UploadFile, :Security, :SecurityScopes, :Boolean, :Optional, :List, :Any)
      expect(R::Parameters.constants).to contain_exactly(:Path, :Query, :Header, :Cookie, :Body, :Form, :Upload,
                                                         :Request, :Response, :Dep, :UploadFile, :Security, :SecurityScopes, :Boolean, :Optional, :List,
                                                         :Any)
    end
  end

  RSpec.describe "per-request laziness" do
    # The request context is a separate object, so the endpoint instance has no ivars at all.
    it "leaves the endpoint instance a plain object: no framework state on it" do
      out = Models.build(v: ANY)
      seen = {}
      klass = endpoint do
        Get "/lazy/{id}"
        Output out
        Params id: Path[Integer], request: Request
        define_method(:lazy) do |id:, request:|
          seen[:ivars] = instance_variables
          { v: [id, request.path] }
        end
      end
      expect(body_of(request(build(klass), :get, "/lazy/3"))).to eq("v" => [3, "/lazy/3"])
      expect(seen[:ivars]).to eq([])
    end
  end
end
