# frozen_string_literal: true

# Time and Date parameters and outputs: Ruby's own classes, read by adornment-model (its formats,
# ISO 8601 by default) and written as ISO 8601. Block-bodied endpoints resolve constants
# lexically, so the examples live in a module that includes the markers.
module TemporalSpec
  include Adornment::API::Parameters

  RSpec.describe "Time and Date" do
    before do
      stub_const("BookingIn", Class.new do
        include Adornment::Model[]

        Field Time, ge: Time.utc(2020)
        attr_reader :starts_at
      end)
      stub_const("BookingOut", Class.new do
        include Adornment::Model[]

        Field Time
        attr_reader :starts_at

        Field Date
        attr_reader :day
      end)
    end

    let(:app) do
      build(endpoint do
        Get "/bookings/{day}"
        Output BookingOut
        Params day: Path[Date],
               since: Header[Optional[Time], alias: "If-Modified-Since", format: :httpdate, default: nil],
               at: Query[Optional[Time], format: ["%d/%m/%Y %H:%M", :iso8601], default: nil]
        define_method(:show) { |day:, since:, at:| { starts_at: at || since || Time.utc(2026, 10, 25, 10, 0, 0.5r), day: day } }

        Post "/bookings"
        Output BookingOut, status: 201
        Params booking: Body[BookingIn]
        define_method(:create) { |booking:| { starts_at: booking.starts_at, day: booking.starts_at.to_date } }
      end)
    end

    it "reads path, query and header values in their formats, and writes ISO 8601" do
      expect(body_of(request(app, :get, "/bookings/2026-10-25"))).to eq("starts_at" => "2026-10-25T10:00:00.500000Z", "day" => "2026-10-25")
      expect(body_of(request(app, :get, "/bookings/2026-10-25?at=25/10/2026%2013:45"))["starts_at"]).to eq("2026-10-25T13:45:00Z")
      expect(body_of(request(app, :get, "/bookings/2026-10-25?at=2026-10-25T13:45:00%2B09:00"))["starts_at"]).to eq("2026-10-25T13:45:00+09:00")
      since = request(app, :get, "/bookings/2026-10-25", env: { "HTTP_IF_MODIFIED_SINCE" => "Sun, 25 Oct 2026 10:00:00 GMT" })
      expect(body_of(since)["starts_at"]).to eq("2026-10-25T10:00:00Z")
    end

    it "answers one 422 naming the formats of every value it could not read" do
      response = request(app, :get, "/bookings/2026-02-30?at=soon")
      expect(response.status).to eq(422)
      expect(body_of(response)["detail"]).to eq(
        [{ "loc" => %w[path day], "msg" => "Input should be a valid date in the format ISO 8601", "type" => "date_parsing",
           "ctx" => { "format" => "ISO 8601" } },
         { "loc" => %w[query at], "msg" => "Input should be a valid datetime in the format %d/%m/%Y %H:%M or ISO 8601",
           "type" => "datetime_parsing", "ctx" => { "format" => "%d/%m/%Y %H:%M or ISO 8601" } }]
      )
    end

    it "validates JSON bodies, bounds shown as ISO 8601" do
      created = request(app, :post, "/bookings", json: { starts_at: "2026-10-25T10:00:00+09:00" })
      expect([created.status, body_of(created)]).to eq([201, { "starts_at" => "2026-10-25T10:00:00+09:00", "day" => "2026-10-25" }])
      early = body_of(request(app, :post, "/bookings", json: { starts_at: "2019-10-25T10:00:00Z" }))["detail"].first
      expect(early).to include("type" => "greater_than_equal", "msg" => "Input should be greater than or equal to 2020-01-01T00:00:00Z",
                               "ctx" => { "ge" => "2020-01-01T00:00:00Z" })
    end

    it "documents ISO 8601 as format date / date-time, and other formats with examples" do
      parameters = app.openapi["paths"]["/bookings/{day}"]["get"]["parameters"].to_h { |p| [p["name"], p["schema"]] }
      expect(parameters["day"]).to eq("type" => "string", "format" => "date", "title" => "Day")
      expect(parameters["at"]).to include("type" => %w[string null], "examples" => ["25/10/2026 13:45", "2026-10-25T13:45:30Z"])
      expect(parameters["If-Modified-Since"]).to include("examples" => ["Sun, 25 Oct 2026 13:45:30 GMT"])
      expect(app.openapi["components"]["schemas"]["BookingOut"]["properties"]["starts_at"]).to include("format" => "date-time")
    end
  end
end
