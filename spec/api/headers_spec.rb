# frozen_string_literal: true

# Response headers: a Hash that finds a name in any case, and writes it in lower case (Rack 3).
RSpec.describe Adornment::API::Headers do
  let(:headers) { described_class.from("Content-Type" => "text/plain", "X-Trace" => "a") }

  it "keeps names in lower case, however they are written" do
    headers["ETag"] = "1"
    headers.store("X-Page", "2")
    headers.merge!({ "X-Trace" => "b" }, { "Vary" => "accept" })
    expect(headers).to eq("content-type" => "text/plain", "x-trace" => "b", "etag" => "1", "x-page" => "2", "vary" => "accept")
  end

  it "finds a name in any case, Symbols too" do
    expect([headers["X-TRACE"], headers[:"x-trace"], headers.fetch("X-Trace"), { sent: headers }.dig(:sent, "X-Trace")]).to all(eq("a"))
    expect(%i[key? has_key? include? member?].map { |method| headers.public_send(method, "CONTENT-TYPE") }).to all(be(true))
    expect([headers.fetch("ETag", "none"), headers.fetch("ETag", &:upcase)]).to eq(%w[none ETAG])
    expect([headers.delete("X-Trace"), headers.keys]).to eq(["a", ["content-type"]])
  end

  it "merges into a copy" do
    merged = headers.merge("X-Trace" => "b")
    expect([merged.class, merged["x-trace"], headers["x-trace"]]).to eq([described_class, "b", "a"])
  end
end
