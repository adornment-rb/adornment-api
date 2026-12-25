# frozen_string_literal: true

# Where the errors of a resource class point in the JSON:API document the client sent: the place
# the value was read from, which for a related resource is `included` or the link itself.
module JSONAPIRequestPointersSpec
  class Tag
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "tags"]

    Field Integer
    attr_reader :id

    Field String, default: Unset
    attr_reader :label
  end

  class Post
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "posts", id_attribute: true]

    Field Integer
    attr_reader :id

    Field Tag, default: Unset
    attr_reader :main_tag

    Field List[Tag, validate: :known], default: Unset
    attr_reader :tags

    Validates(:main_tag)
    def self.known(tag) = tag.id < 100 ? tag : Adornment::Model.error("unknown tag")
  end

  class Duplicate < Adornment::API::HTTPError[status: 409]
  end

  class PostsEndpoint
    include Adornment::API::Endpoint

    Post "/posts"
    Output nil, status: 204
    Params post: Body[JSONAPI[JSONAPIRequestPointersSpec::Post]]
    def create(post:) = nil

    Post "/duplicates"
    Output nil, status: 204
    Raises JSONAPIRequestPointersSpec::Duplicate
    Params post: Body[JSONAPI[JSONAPIRequestPointersSpec::Post]]
    def duplicate(post:) = raise(JSONAPIRequestPointersSpec::Duplicate.new.at(:post, :tags, 0))
  end
end

RSpec.describe "JSON:API error pointers" do
  let(:app) { build(JSONAPIRequestPointersSpec::PostsEndpoint, error_renderer: :json_api) }

  # The detail and the pointer of the only error of this document.
  def error_of(data, included: nil, path: "/posts", status: 422)
    document = { data: { type: "posts", **data }, included: included }.compact
    response = request(app, :post, path, json: document, env: { "CONTENT_TYPE" => "application/vnd.api+json" })
    errors = body_of(response)["errors"]
    expect([response.status, errors.size]).to eq([status, 1])
    [errors[0]["detail"], errors[0].dig("source", "pointer")]
  end

  def tag(id, **members) = { type: "tags", id: id, **members }

  not_an_integer = "Input should be a valid integer, unable to parse string as an integer"

  it "name the id where it was sent: beside the type, or among the attributes" do
    expect(error_of({ id: "one" })).to eq([not_an_integer, "/data/id"])
    expect(error_of({ attributes: { id: "one" } })).to eq([not_an_integer, "/data/attributes/id"])
  end

  it "name a linked resource by its link, or by its place in included" do
    links = { main_tag: { data: tag("x") } }
    expect(error_of({ id: 1, relationships: links })).to eq([not_an_integer, "/data/relationships/main_tag/data/id"])
    expect(error_of({ id: 1, relationships: links }, included: [tag("1"), tag("x")])).to eq([not_an_integer, "/included/1/id"])
  end

  it "name a whole linked resource that a validator refuses" do
    expect(error_of({ id: 1, relationships: { main_tag: { data: tag(100) } } })).to eq(["unknown tag", "/data/relationships/main_tag/data"])
    links = { tags: { data: [tag(1), tag(100)] } }
    expect(error_of({ id: 1, relationships: links })).to eq(["unknown tag", "/data/relationships/tags/data/1"])
    expect(error_of({ id: 1, relationships: links }, included: [tag(100, attributes: { label: "new" })])).to eq(["unknown tag", "/included/0"])
  end

  it "name what an action refuses, in its own terms" do
    links = { tags: { data: [tag(1)] } }
    expect(error_of({ id: 1, relationships: links }, path: "/duplicates", status: 409)).to eq([nil, "/data/relationships/tags/data/0"])
  end

  it "name a link that is null where a resource is needed" do
    expect(error_of({ id: 1, relationships: { main_tag: { data: nil } } }).last).to eq("/data/relationships/main_tag")
    expect(error_of({ id: 1, relationships: { tags: { data: [tag(1), nil] } } }).last).to eq("/data/relationships/tags/data/1")
  end
end
