# frozen_string_literal: true

# Where an error's `at(...)` puts it. The path is in the action's terms (a parameter, then field
# names and indexes); the answer names the place in the request, or nothing when there is no such
# place: a source is never guessed.
module ErrorSourcesSpec
  class Basket
    include Adornment::Model[]

    Field Map[String, Integer], default: {}
    attr_reader :item_counts

    Field List[String], default: []
    attr_reader :colors
  end

  class Tracing
    include Adornment::Model[]

    Field Optional[String], default: nil
    attr_reader :x_trace
  end

  class Rejected < Adornment::API::HTTPError[status: 409]; end

  # Every action raises what `error` holds.
  class BasketsEndpoint
    include Adornment::API::Endpoint

    class << self
      attr_accessor :error
    end

    Post "/baskets/{id}"
    Output nil, status: 204
    Raises Rejected
    Params id: Path[Integer], basket: Body[Basket], tags: Query[List[String], default: []], tracing: Header[Tracing]
    def update(id:, basket:, tags:, tracing:) = raise(self.class.error)

    Post "/uploads"
    Output nil, status: 204
    Raises Rejected
    Params label: Form[String], file: Upload
    def upload(label:, file:) = raise(self.class.error)
  end
end

RSpec.describe "error sources" do
  basket = { itemCounts: { redApple: 3 }, colors: %w[red green] }

  def app(casing: :camel) = build(ErrorSourcesSpec::BasketsEndpoint, error_renderer: :json_api, casing: casing)

  # The `source` of the only error of the answer.
  def source_in(response)
    errors = body_of(response)["errors"]
    expect(errors.size).to eq(1)
    errors[0]["source"]
  end

  describe "of a JSON body, a query and a path" do
    {
      %i[basket item_counts] => { "pointer" => "/itemCounts" },
      %i[basket item_counts red_apple] => { "pointer" => "/itemCounts/redApple" },
      [:basket, :item_counts, "red_apple"] => { "pointer" => "/itemCounts/redApple" },
      [:basket, :item_counts, 0] => nil, # a map has keys, not indexes
      [:basket, :colors, 1] => { "pointer" => "/colors/1" },
      %i[basket colors first] => nil,
      [:tags] => { "parameter" => "tags" },
      [:tags, 0] => { "parameter" => "tags" }, # the query repeats one name for every item
      %i[tags first] => nil,
      %i[id digits] => nil,
      [] => nil
    }.each do |path, expected|
      it "is #{expected.inspect} for at(#{path.map(&:inspect).join(', ')})" do
        ErrorSourcesSpec::BasketsEndpoint.error = ErrorSourcesSpec::Rejected.new.at(*path)
        response = request(app, :post, "/baskets/1?tags=a", json: basket)
        expect([response.status, source_in(response)]).to eq([409, expected])
      end
    end
  end

  it "has the declared names when the app has no casing" do
    ErrorSourcesSpec::BasketsEndpoint.error = ErrorSourcesSpec::Rejected.new.at(:basket, :item_counts, :red_apple)
    response = request(app(casing: :declared), :post, "/baskets/1", json: { item_counts: { red_apple: 3 } })
    expect(source_in(response)).to eq("pointer" => "/item_counts/red_apple")
  end

  it "is absent for a form and its files: a pointer is into a JSON document" do
    [[:label], [:label, 0], [:file]].each do |path|
      ErrorSourcesSpec::BasketsEndpoint.error = ErrorSourcesSpec::Rejected.new.at(*path)
      response = request(app, :post, "/uploads", env: multipart([%w[label x], ["file", ["a.txt", "a"]]]))
      expect([response.status, source_in(response)]).to eq([409, nil])
    end
  end

  it "is absent for a header that no one name is at fault for" do
    response = request(app, :post, "/baskets/1", json: basket, env: { "HTTP_X_TRACE" => "a\0b" })
    expect([response.status, source_in(response)]).to eq([422, nil])
  end

  it "is checked against the body for the details an action writes too" do
    { ["body", "colors", 0] => { "pointer" => "/colors/0" }, %w[body colors first] => nil }.each do |loc, expected|
      detail = R::ErrorDetail.new(type: "sold_out", loc: loc, msg: "Sold out")
      ErrorSourcesSpec::BasketsEndpoint.error = R::RequestValidationError.new(details: [detail])
      expect(source_in(request(app, :post, "/baskets/1", json: basket))).to eq(expected)
    end
  end
end
