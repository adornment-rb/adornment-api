# frozen_string_literal: true

require "timeout"

# A JSON:API request body is read once for every chain of relationships to a resource: what bounds
# that work, and the depth of the chains.
module JSONAPIRequestLimitsSpec
  class Person
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "people"]

    Field Optional[String], default: nil
    attr_reader :id

    Field Optional[String], default: nil
    attr_reader :name

    Field List[Person], default: []
    attr_reader :friends

    Field Optional[Person], default: nil
    attr_reader :boss
  end

  # Two types that list each other.
  class Tag
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "tags"]

    Field Optional[String], default: nil
    attr_reader :id
  end

  class Article
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Optional[String], default: nil
    attr_reader :id

    Field List[Tag], default: []
    attr_reader :tags
  end

  class Tag
    Field List[Article], default: []
    attr_reader :articles
  end

  class Count
    include Adornment::Model[]

    Field Integer
    attr_reader :people
  end

  class Boss
    include Adornment::Model[]

    Field Integer
    attr_reader :people

    Field Optional[String]
    attr_reader :boss
  end

  class PeopleEndpoint
    include Adornment::API::Endpoint

    def self.count(person) = 1 + person.friends.sum { |friend| count(friend) } + (person.boss ? count(person.boss) : 0)

    Post "/people"
    Output Count
    Params person: Body[JSONAPI[Person]]
    def create(person:) = { people: self.class.count(person) }

    Post "/lenient"
    Output Count
    Params person: Body[JSONAPI[Person, lenient: true]]
    def lenient(person:) = { people: self.class.count(person) }

    Post "/boss"
    Output Boss
    Params person: Body[JSONAPI[Person]]
    def boss(person:) = { people: self.class.count(person), boss: person.boss&.name }

    Post "/articles"
    Output Count
    Params article: Body[JSONAPI[Article]]
    def article(article:) = { people: article.tags.size }

    Get "/people/{id}"
    Output JSONAPI[Person], selection: true
    Params id: Path[String]
    def show(id:) = { id: id, name: "Ada", friends: [], boss: nil }
  end
end

RSpec.describe "JSON:API request documents: limits" do
  let(:client) { Rack::MockRequest.new(Class.new(Adornment::API::App[strict: true]) { mount JSONAPIRequestLimitsSpec::PeopleEndpoint }.new) }

  def identifier(id, type = "people") = { type: type, id: id.to_s }

  # Sends it where a server would run it: with little stack (a Fiber's is Ruby's smallest), and
  # within a second.
  def post(path, document)
    body = JSON.generate(document)
    response = Timeout.timeout(1) { Fiber.new { client.post(path, "CONTENT_TYPE" => "application/vnd.api+json", input: body) }.resume }
    [response.status, JSON.parse(response.body)]
  end

  # `count` people, each a friend of all the others.
  def clique(count)
    ids = (1..count).to_a
    { data: { type: "people", relationships: { friends: { data: ids.map { |id| identifier(id) } } } },
      included: ids.map { |id| identifier(id).merge(relationships: { friends: { data: (ids - [id]).map { |other| identifier(other) } } }) } }
  end

  # `count` people, each the boss of the one before.
  def chain(count)
    people = (1..count).map { |id| identifier(id).merge(relationships: { boss: { data: (identifier(id + 1) if id < count) } }) }
    { data: { type: "people", relationships: { boss: { data: identifier(1) } } }, included: people }
  end

  let(:too_many) do
    lambda do |included|
      limit = 10_000 + (4 * included)
      [422, { "detail" => [{ "loc" => %w[body included], "type" => "too_many_resources", "ctx" => { "max_resources" => limit },
                             "msg" => "Input should take at most #{limit} resource reads: a resource is read once " \
                                      "for every chain of relationships that leads to it" }] }]
    end
  end

  it "reads resources that all link to each other while there are few chains of relationships" do
    expect(post("/people", clique(3))).to eq([200, { "people" => 34 }])
    expect(post("/people", clique(6))).to eq([200, { "people" => 9787 }])
  end

  it "refuses a document that would be read along more chains than its size allows, at once" do
    expect(post("/people", clique(7))).to eq(too_many.call(7))
    expect(post("/people", clique(9))).to eq(too_many.call(9))
    expect(post("/people", clique(40))).to eq(too_many.call(40))
  end

  it "refuses two types that list each other the same way" do
    tags = (1..6).map { |id| identifier("t#{id}", "tags") }
    articles = (1..6).map { |id| identifier("a#{id}", "articles") }
    included = tags.map { |tag| tag.merge(relationships: { articles: { data: articles } }) } +
               articles.map { |article| article.merge(relationships: { tags: { data: tags } }) }
    expect(post("/articles", { data: { type: "articles", relationships: { tags: { data: tags } } }, included: included })).to eq(too_many.call(12))
  end

  it "bounds a lenient document, whose to-many relationships take every included resource of their type" do
    loose = -> (count) { { data: { type: "people" }, included: (1..count).map { |id| identifier(id) } } }
    expect(post("/lenient", loose.call(4))).to eq([200, { "people" => 65 }])
    expect(post("/lenient", loose.call(9))).to eq(too_many.call(9))
  end

  it "allows more reads for a document that includes more: a thousand people with one boss" do
    people = (1..1000).map { |id| identifier(id).merge(attributes: { name: "p#{id}" }, relationships: { boss: { data: identifier(0) } }) }
    document = { data: { type: "people", relationships: { friends: { data: (1..1000).map { |id| identifier(id) } } } },
                 included: [*people, identifier(0)] }
    expect(post("/people", document)).to eq([200, { "people" => 2001 }])
  end

  it "refuses a second included resource with one type and id; a lenient document reads the first" do
    document = { data: { type: "people", relationships: { boss: { data: identifier(1) } } },
                 included: [identifier(1).merge(relationships: { boss: { data: identifier(2) } }), identifier(1), identifier(2), identifier(1)] }
    again = lambda do |index|
      { "loc" => ["body", "included", index], "msg" => "Input should include a resource once: an earlier one has this type and id",
        "type" => "duplicate_resource", "ctx" => { "type" => "people", "id" => "1" } }
    end
    expect(post("/people", document)).to eq([422, { "detail" => [again.call(1)] }]) # the first repeat stands for all of them
    expect(post("/people", document.merge(included: document[:included].first(1) + [identifier(2)]))).to eq([200, { "people" => 3 }])
    expect(post("/lenient", document).first).to eq(200)
  end

  it "answers a resource included many times with one error, in the time of reading it" do
    document = { data: { type: "people" }, included: [identifier(1)] * 100_000 }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    status, body = post("/people", document)
    expect([status, body["detail"].map { |each| each["loc"] }]).to eq([422, [["body", "included", 1]]])
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1 # 0.05 s; 3 s when every repeat was listed
  end

  it "finds no included resource for an identifier without an id" do
    named = { type: "people", attributes: { name: "anonymous" } }
    [{ type: "people" }, { type: "people", id: nil }].each do |nameless|
      document = { data: { type: "people", relationships: { boss: { data: nameless } } }, included: [named, named.merge(id: nil)] }
      expect(post("/boss", document)).to eq([200, { "people" => 2, "boss" => nil }])
    end
    document = { data: { type: "people", relationships: { boss: { data: identifier(1) } } }, included: [named, named.merge(id: "1")] }
    expect(post("/boss", document)).to eq([200, { "people" => 2, "boss" => "anonymous" }])
  end

  it "answers a chain of resources deeper than the class allows as the model does, at any length" do
    deep = [422, { "detail" => [{ "loc" => ["body", "included", 64, "attributes"], "msg" => "Input is nested deeper than 64 levels",
                                  "type" => "depth_exceeded", "ctx" => { "max_depth" => 64 } }] }]
    expect(post("/people", chain(64))).to eq([200, { "people" => 65 }])
    expect(post("/people", chain(65))).to eq(deep)
    expect(post("/people", chain(1000))).to eq(deep)
    expect(post("/people", chain(10_000))).to eq(deep)
  end

  it "reports a resource that is too deep once, however many chains lead to it" do
    links = (1..65).to_h { |id| [id, id < 65 ? [identifier(id + 1)] : []] }
    links[64] *= 2 # two chains to the one that is too deep
    people = links.map { |id, friends| identifier(id).merge(relationships: { friends: { data: friends } }) }
    status, body = post("/people", { data: { type: "people", relationships: { friends: { data: [identifier(1)] } } }, included: people })
    expect([status, body["detail"].map { |detail| detail.values_at("loc", "type") }]).to eq([422, [[["body", "included", 64, "attributes"], "depth_exceeded"]]])
  end
end

RSpec.describe "JSON:API selection: limits" do
  let(:client) { Rack::MockRequest.new(Class.new(Adornment::API::App[strict: true]) { mount JSONAPIRequestLimitsSpec::PeopleEndpoint }.new) }

  # With little stack and within a second, as a request body is sent above.
  def get(include)
    response = Timeout.timeout(1) { Fiber.new { client.get("/people/1?include=#{include}") }.resume }
    [response.status, JSON.parse(response.body)]
  end

  def refused(message) = [400, { "code" => "bad_request", "message" => message }]

  it "follows a path of relationships as deep as a model nests, and refuses a longer one as it does an unknown one" do
    expect(get("boss.nobody")).to eq(refused('include path "boss.nobody": people has no relationship "nobody"'))
    expect(get(Array.new(64, "boss").join(".")).first).to eq(200)
    too_deep = refused('include path "boss.boss.boss.boss.boss.boss.boss.boss...." follows more than 64 relationships')
    expect(get(Array.new(65, "boss").join("."))).to eq(too_deep)
    expect(get(Array.new(10_000, "boss").join("."))).to eq(too_deep)
  end

  it "takes 256 paths and refuses more" do
    expect(get(Array.new(256, "boss.friends").join(",")).first).to eq(200)
    expect(get(Array.new(257, "boss").join(","))).to eq(refused("include lists 257 paths, more than 256"))
    expect(get(Array.new(20_000, "a").join(","))).to eq(refused("include lists 20000 paths, more than 256"))
  end
end
