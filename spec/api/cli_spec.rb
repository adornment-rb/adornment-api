# frozen_string_literal: true

require "adornment/api/cli"
require "open3"
require "rbconfig"
require "tmpdir"

# The `adorn` command. What it writes is run: a new app and one with resources in it pass their own specs,
# and so does a resource added to a copy of the shop example.
RSpec.describe Adornment::API::CLI do
  around { |example| Dir.mktmpdir { |dir| (@dir = File.realpath(dir)) && example.run } }

  attr_reader :dir

  # @return [Array(Integer, String, String)] the exit status, and what was printed
  def adorn(*argv, at: dir)
    out = StringIO.new
    err = StringIO.new
    [described_class.run(argv, dir: at, out: out, err: err), out.string, err.string]
  end

  def refusal(...) = adorn(...).then { |status, out, err| [status, out, err.delete_prefix("adorn: ").chomp] }

  def read(path) = File.read(File.join(dir, path), encoding: "UTF-8")

  def files = Dir.glob("**/*", File::FNM_DOTMATCH, base: dir).select { |path| File.file?(File.join(dir, path)) }.sort

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
    File.write(File.join(dir, path), text)
  end

  # Runs Ruby on this package's bundle.
  def run(*command, at: dir, env: {})
    gemfile = defined?(Bundler) ? Bundler.default_gemfile.to_s : File.expand_path("../../Gemfile", __dir__)
    Open3.capture2e({ "BUNDLE_GEMFILE" => gemfile, "COVERAGE" => nil, **env }, RbConfig.ruby, "-S", "bundle", "exec", *command, chdir: at)
  end

  def app_class(body = "") = write("shop_app.rb", "module Shop\n  class ShopApp < Adornment::API::App\n#{body}  end\nend\n")

  describe "the command line" do
    it "shows how it is used, without arguments and with --help" do
      expect([adorn, adorn("--help")]).to all(match([0, /\AUsage:.*adorn endpoint NAME.*--pretend/m, ""]))
    end

    it "refuses what it cannot read" do
      expect(refusal("generate", "resource", "book")).to eq([1, "", "cannot read `generate resource book`: see adorn --help"])
      expect(refusal("routes", "--wat")).to eq([1, "", "invalid option: --wat"])
    end

    it "is an executable, and reads UTF-8 whatever the locale" do
      write("cafe_app.rb", "module Cafe\n  class CafeApp < Adornment::API::App[info: { title: \"Café\" }]\n  end\nend\n")
      out, status = run("ruby", "-I", LIB, File.expand_path("../../exe/adorn", __dir__), "generate", "resource", "drink", 'name:String, description: "Café"',
                        env: { "LC_ALL" => "C" })
      expect([status.exitstatus, out.lines.last]).to eq([0, "change  cafe_app.rb\n"])
      expect(read("cafe_app.rb")).to include("title: \"Café\" }]\n    mount DrinksRoutes\n")
      expect(read("schemas/create_drink_request.rb")).to include('Field String, description: "Café"')
    end
  end

  describe "adorn new and adorn generate" do
    it "write an app that passes its own specs, with every type of field" do
      expect(adorn("new", "book-store")).to match([0, %r{create  book-store/book_store_app\.rb.*cd book-store && bundle install}m, ""])
      app = File.join(dir, "book-store")
      expect(adorn("generate", "model", "AuthorResponse", "name:String", at: app)).to eq([0, "create  schemas/author_response.rb\n", ""])
      fields = ["title:String, min_length: 6", "code:String, max_length: 2", "state:String, in: %w[new used]", "pages:Integer, ge: 18", "price:Float, gt: 0",
                "active:Boolean", "sold_at:Time", "released_on:Date", "tags:List[String], max_items: 3", "scores:Map[String, Integer]", "extra:Any",
                "note:Optional[String], default: nil", "stock:Integer, default: 0", "seen:String, default: Unset", "isbn:String, key: \"isbn-13\"",
                "authors:List[AuthorResponse], default: []", "main:AuthorResponse, examples: [{ name: \"Ann\" }]", "sku:String, pattern: /\\A[A-Z]+\\z/, examples: [\"ABC\"]"]
      expect(adorn("generate", "resource", "book", *fields, at: app)).to match([0, /^change  book_store_app\.rb$/, ""])
      expect(adorn("generate", "resource", "Category", "name:String, default: \"x\"", at: app).first).to eq(0)
      expect(adorn("generate", "resource", "order_line", "count:Integer", "--plural", "lines", at: app).first).to eq(0)
      expect(files.grep(%r{/routes/})).to eq(%w[books categories health lines].flat_map { |name| ["book-store/routes/#{name}.rb", "book-store/spec/routes/#{name}_spec.rb"] }.sort)
      out, status = run("rspec", at: app)
      expect(status).to be_success, out
      expect(out).to include("22 examples, 0 failures")
      expect(File.read(File.join(app, "book_store_app.rb")).scan(/mount \w+/)).to eq(["mount HealthRoutes", "mount BooksRoutes", "mount CategoriesRoutes", "mount LinesRoutes"])
    end

    it "write a resource that works in the shop example" do
      FileUtils.cp_r("#{File.expand_path('../../examples/shop', __dir__)}/.", dir)
      expect(adorn("generate", "resource", "supplier", "name:String", "rating:Integer, ge: 1")).to match([0, /^change  shop_app\.rb$/, ""])
      out, status = run("rspec", "spec/routes/suppliers_spec.rb")
      expect(status).to be_success, out
      expect(out).to include("7 examples, 0 failures")
    end

    it "declare each field as it was given, and in a response without the rules for a request" do
      app_class
      adorn("generate", "resource", "book", "title:String, min_length: 1, \"key\": \"name\", description: \"On the cover\"", "tags:List[String], max_items: 3, default: []",
            "seen:String, default:Unset")
      declared = %w[book_response create_book_request update_book_request].map { |name| read("schemas/#{name}.rb").scan(/Field .*/) }
      expect(declared).to eq([["Field Integer", 'Field String, "key": "name", description: "On the cover"', "Field List[String]", "Field String, default:Unset"],
                              ['Field String, min_length: 1, "key": "name", description: "On the cover"', "Field List[String], max_items: 3, default: []",
                               "Field String, default:Unset"],
                              ['Field String, min_length: 1, "key": "name", description: "On the cover", default: Unset', "Field List[String], max_items: 3, default: Unset",
                               "Field String, default: Unset"]])
    end

    it "mount the endpoint after the others, or first" do
      app_class
      adorn("generate", "resource", "book", "title:String")
      adorn("generate", "resource", "shelf", "title:String", "--plural", "shelves")
      expect(read("shop_app.rb")).to eq("module Shop\n  class ShopApp < Adornment::API::App\n    mount BooksRoutes\n    mount ShelvesRoutes\n  end\nend\n")
    end

    it "mount the endpoint in the class, not in a text it holds, and in a class with a rescue" do
      write("shop_app.rb", <<~RUBY)
        module Shop
          class ShopApp < Adornment::API::App[info: { description: <<~MD, title: <<~TITLE }]
            Parts.
          MD
            Shop
          TITLE
          rescue NameError
            raise
          end
        end
      RUBY
      adorn("generate", "resource", "book", "title:String")
      expect(read("shop_app.rb")).to include("  TITLE\n    mount BooksRoutes\n  rescue NameError\n")
      adorn("generate", "resource", "shelf", "title:String", "--plural", "shelves")
      expect(read("shop_app.rb")).to include("  TITLE\n    mount BooksRoutes\n    mount ShelvesRoutes\n  rescue NameError\n")
    end

    it "write a repository that does not give the id of a deleted row again" do
      app_class
      adorn("generate", "resource", "book", "title:String")
      books = stub_const("Shop", Module.new)
      books.const_set(:BookNotFoundError, Class.new(StandardError))
      books.module_eval(read("repositories/book_repository.rb").sub("module Shop", "module ::Shop"))
      books = Shop::BookRepository.new
      ids = Array.new(2) { books.create({ title: "x" })[:id] }
      books.delete(2)
      expect([*ids, books.create({ title: "y" })[:id], books.all.map { |row| row[:id] }]).to eq([1, 2, 3, [1, 3]])
      expect { books.delete(2) }.to raise_error(Shop::BookNotFoundError)
    end

    it "take back what they wrote when a file cannot be written" do
      app_class
      write("repositories", "a file, not a folder")
      status, _, err = adorn("generate", "resource", "book", "title:String")
      expect([status, err]).to match([1, /\Aadorn: nothing written: .*repositories/])
      expect(files).to eq(["repositories", "shop_app.rb"])
      expect(read("shop_app.rb")).not_to include("mount")
    end

    it "write nothing with --pretend" do
      app_class
      status, out, = adorn("generate", "resource", "box", "size:Integer", "--pretend")
      expect([status, out.lines.first, out.lines.last, files]).to eq([0, "would create  schemas/box_response.rb\n", "would change  shop_app.rb\n", ["shop_app.rb"]])
    end

    it "write nothing over a file that is there" do
      app_class
      write("errors/book_not_found_error.rb", "# mine")
      expect(refusal("generate", "resource", "book", "title:String")).to eq([1, "", "nothing written, already there: errors/book_not_found_error.rb"])
      expect(files).to eq(["errors/book_not_found_error.rb", "shop_app.rb"])
    end

    it "refuse a field the model would refuse, in its words" do
      app_class
      {
        "price" => "\"price\" is not a field: write name:Type, as in title:String or 'price:Float, gt: 0'",
        "price:float" => "price: there is no type float: did you mean Float?",
        "price:Money" => "price: there is no type Money, here or in schemas/",
        "price:Float, min_length: 1" => "price: min_length: is not a constraint of Float fields (allowed: gt:, ge:, lt:, le:, in:)",
        "price:Float," => "price: cannot read `Float,` as what follows Field",
        "price:Float; exit" => "price: cannot read `Float; exit` as what follows Field",
        "price:Float, 1" => "price: cannot read `Float, 1` as what follows Field",
        "price:Float, **{}" => "price: cannot read `Float, **{}` as what follows Field"
      }.each { |field, message| expect(refusal("generate", "model", "book", field)).to eq([1, "", message]) }
      expect(files).to eq(["shop_app.rb"])
    end

    it "refuse a name or fields that do not make a resource" do
      app_class
      {
        ["../book", "title:String"] => "\"../book\" is not a name: use letters, digits, _ and -",
        ["class", "title:String"] => "that name makes no valid Ruby: choose another one",
        ["nil", "title:String"] => "that name makes no valid Ruby: choose another one",
        ["book", "title:String", "--plural", "self"] => "that name makes no valid Ruby: choose another one",
        ["change", "title:String"] => "that name makes no valid Ruby: choose another one",
        ["book", "id:Integer"] => "id: the resource has one already",
        ["book", "isbn:String, key: \"id\""] => "id: the resource has one already",
        ["book", "title:String", "title:Integer"] => "given twice: title",
        ["book", "title:String, key: \"name\"", "name:String"] => "given twice: name",
        ["book", "code:String, pattern: /\\A\\d+\\z/"] => "code: the spec needs a value that fits, add one: 'code:String, pattern: /\\A\\d+\\z/, examples: [...]'"
      }.each { |arguments, message| expect(refusal("generate", "resource", *arguments)).to eq([1, "", message]) }
      expect(refusal("new", "string")).to eq([1, "", "String is taken by Ruby or a gem: choose another name"])
      %w[Response Adornment].each do |name|
        expect(refusal("generate", "model", name, "text:String")).to eq([1, "", "#{name} is taken by Ruby or a gem: choose another name"])
      end
      expect(files).to eq(["shop_app.rb"])
    end

    it "need one app class, in a module" do
      message = "needs one app class here, `class ShopApp < Adornment::API::App[...]` in a module, in a .rb file; found "
      expect(refusal("generate", "model", "book", "title:String").last).to eq("#{message}none")
      write("app.rb", "class ItemsApp < Adornment::API::App[strict: true]; end")
      expect(refusal("generate", "model", "book", "title:String").last).to eq("#{message}ItemsApp")
      app_class
      expect(refusal("generate", "model", "book", "title:String").last).to eq("#{message}ItemsApp, Shop::ShopApp")
    end
  end

  describe "adorn routes and adorn endpoint" do
    # Loading defines the app's constants in this process: each example has a module of its own.
    let(:shop) { "Inspected#{SecureRandom.hex(4)}" }

    before { write("config.ru", <<~RUBY) }
      module #{shop}
        class Part
          include Adornment::Model[description: "A part."]

          Field String, pattern: /\\A[A-Z]+\\z/, description: "Printed on it"
          attr_reader :code

          Field Optional[AnyOf[Integer, String]], default: nil
          attr_reader :size

          Field List[Part], default: []
          attr_reader :parts

          Field Map[String, Date], default: -> { {} }
          attr_reader :dates
        end

        class Box
          include Adornment::Model[]

          Field Integer
          attr_reader :litres

          Field Map[String, Integer, gt: 0], key: "holds-now"
          attr_reader :holds
        end

        class PartResource
          include Adornment::Model[]
          include Adornment::API::JSONAPI::Resource[type: "parts"]

          Field Integer
          attr_reader :id

          Field String
          attr_reader :name
        end

        class Missing < Adornment::API::HTTPError[status: 404, description: "No such\\npart"]; end

        KEY = Adornment::API::Security::APIKeyHeader.new(name: "X-Key")
        TOKEN = Adornment::API::Security::OAuth2PasswordBearer.new(token_url: "/token", scopes: { "write" => "Change parts" })

        class Caller
          include Adornment::API::Deps[]

          Params key: Security[KEY], token: Security[TOKEN], needed: SecurityScopes, trace: Header[Optional[String], default: nil]
          def initialize(key:, token:, needed:, trace:) = nil
        end

        class PartsRoutes
          include Adornment::API::Endpoint[prefix: "/parts"]

          Get "/{id}"
          Operation summary: "Show a part"
          Output Part, headers: { "ETag" => String }
          Raises Missing
          Params id: Path[Integer, ge: 1], at: Query[Time]
          def show(id:, at:) = nil

          Post "/"
          Output nil, status: 204
          Params part: Body[Part], caller: Security[Caller, scopes: ["write"]]
          def create(part:, caller:) = nil

          Patch "/{id}"
          Output AnyOf[Part, Box]
          Params id: Path[Integer]
          def update(id:) = nil

          Put "/{id}/image"
          Operation hidden: true
          Output File, type: "image/png"
          Params id: Path[Integer], image: Upload, alt: Form[String, default: ""]
          def image(id:, image:, alt:) = nil

          Get "/"
          Output JSONAPI[PartResource]
          def index = nil

          Delete "/{id}"
          Output nil, status: 204
          Params id: Path[Integer], key: Security[KEY]
          def destroy(id:, key:) = nil
        end

        class BaseApp < Adornment::API::App
          mount PartsRoutes
        end

        class PartsApp < BaseApp
        end
      end
      run #{shop}::PartsApp.new
    RUBY

    it "list the operations of the app that config.ru loads, hidden ones too" do
      expect(adorn("routes")).to eq([0, <<~TEXT, ""])
        GET     /parts/{id}        #{shop}::PartsRoutes#show
        GET     /parts             #{shop}::PartsRoutes#index
        POST    /parts             #{shop}::PartsRoutes#create
        PUT     /parts/{id}/image  #{shop}::PartsRoutes#image
        PATCH   /parts/{id}        #{shop}::PartsRoutes#update
        DELETE  /parts/{id}        #{shop}::PartsRoutes#destroy
      TEXT
    end

    it "describe one action: what it takes and answers, as a Hash, and what it may fail with" do
      expect(adorn("endpoint", "parts#show")).to eq([0, <<~TEXT, ""])
        GET /parts/{id}  #{shop}::PartsRoutes#show  config.ru:59
          Show a part
          Security
            none
          Input
            path
              {
                id: Integer  # ge: 1
              }
            query
              {
                at: Time
              }
          Output
            200  application/json  OK (ETag)
              {
                code: String,                            # pattern: /^[A-Z]+$/; Printed on it
                size: Optional[AnyOf[Integer, String]],
                parts: List[Object],                     # the top-level fields again
                dates: { String => Date }
              }
          Errors
            404  #{shop}::Missing  No such part
            422  built in#{' ' * (shop.size + 1)}  Validation Error
            500  built in#{' ' * (shop.size + 1)}  Internal Server Error
      TEXT
    end

    it "describe what a dependency requires and reads" do
      expect(adorn("endpoint", "#{shop}::PartsRoutes#create")).to eq([0, <<~TEXT, ""])
        POST /parts  #{shop}::PartsRoutes#create  config.ru:64
          Security
            APIKeyHeader (write) and OAuth2PasswordBearer (write)  apiKey header X-Key and oauth2
          Input
            header
              {
                trace: Optional[String]  # default: nil
              }
            body  application/json  A part.
              {
                code: String,                            # pattern: /^[A-Z]+$/; Printed on it
                size: Optional[AnyOf[Integer, String]],  # default: nil
                parts: List[Object],                     # default: []; the top-level fields again
                dates: { String => Date }                # optional
              }
          Output
            204  no body  No Content
          Errors
            401  built in  Unauthorized (WWW-Authenticate)
            422  built in  Validation Error
            500  built in  Internal Server Error
          Dependencies
            #{shop}::Caller
      TEXT
    end

    it "describe forms and files" do
      expect(adorn("endpoint", "PartsRoutes#image")[1]).to include(<<~TEXT.gsub(/^/, "    "))
        body  multipart/form-data
          {
            image: File,
            alt: String   # default: ""
          }
      TEXT
        .and include("    200  image/png  OK\n      File\n")
    end

    it "describe a value that is one of several models" do
      expect(adorn("endpoint", "parts#update")[1]).to include(<<~TEXT.gsub(/^/, "    "))
        200  application/json  OK
          AnyOf[{
            code: String,                            # pattern: /^[A-Z]+$/; Printed on it
            size: Optional[AnyOf[Integer, String]],
            parts: List[Object],                     # the top-level fields again
            dates: { String => Date }
          }, {
            litres: Integer,
            "holds-now": { String => Integer }       # each value gt: 0
          }]
      TEXT
    end

    it "describe a JSON:API document, and leave out what an action does not have" do
      expect(adorn("endpoint", "parts#index")).to eq([0, <<~TEXT, ""])
        GET /parts  #{shop}::PartsRoutes#index  config.ru:79
          Security
            none
          Output
            200  application/vnd.api+json  OK
              {
                data: Optional[{
                  type: "parts",
                  id: String,
                  attributes: {      # optional
                    name: String     # optional
                  }
                }],
                included: List[Any]  # max_items: 0, optional
              }
          Errors
            406  built in  Not Acceptable
            415  built in  Unsupported Media Type
            500  built in  Internal Server Error
      TEXT
    end

    it "describe every action of an endpoint" do
      expect(adorn("endpoint", "parts")[1].scan(/(?:\A|\n\n)([A-Z]+ \S+)/).flatten)
        .to eq(["GET /parts/{id}", "GET /parts", "POST /parts", "PUT /parts/{id}/image", "PATCH /parts/{id}", "DELETE /parts/{id}"])
    end

    it "find a class whose name ends in Endpoint by its short name too" do
      write("config.ru", read("config.ru").gsub("PartsRoutes", "PartsEndpoint"))
      expect(adorn("endpoint", "parts#update")[1]).to start_with("PATCH /parts/{id}  #{shop}::PartsEndpoint#update")
    end

    it "say Object of an object whose fields the document does not name" do
      require "adornment/api/cli/schema_text"
      expect(described_class::SchemaText.new({}).lines({ "type" => "object" })).to eq([["Object"]])
    end

    it "refuse an endpoint there is not" do
      expect(refusal("endpoint", "parts#nope")).to eq([1, "", "no endpoint parts#nope: adorn routes lists them"])
    end

    it "report what is wrong with an app that does not build" do
      write("config.ru", read("config.ru").sub("Output nil, status: 204\n", ""))
      expect(refusal("routes")).to match([1, "", /PartsRoutes#create.*Output/])
    end

    it "need a config.ru that loads an app" do
      write("config.ru", "run -> (env) { [200, {}, []] }")
      expect(refusal("routes").last).to eq("config.ru loads no app class")
      FileUtils.rm(File.join(dir, "config.ru"))
      expect(refusal("routes").last).to eq("no config.ru here: run it in the app's folder")
    end
  end
end
