# frozen_string_literal: true

require_relative "../../benchmarks/cases"
require_relative "../../benchmarks/driver"

# The benchmarks themselves: the drivers' arithmetic, and the workers in processes of their own,
# for a moment only. That the two request apps answer alike is roda_benchmark_spec.rb's.
RSpec.describe "the benchmarks" do
  def worker(name, env) = Driver.measure(File.expand_path("../../benchmarks/#{name}", __dir__), env)

  it "take the median, and call what is less than 3 % apart the same" do
    expect([Driver.median([3, 1, 2]), Driver.median([4, 1, 2, 3])]).to eq([2, 2.5])
    expect(Driver.medians([{ "ms" => 1 }, { "ms" => 9 }, { "ms" => 2 }])).to eq("ms" => 2)
    expect([Driver.change(100, 150), Driver.change(100, 80), Driver.change(100, 102)]).to eq(["+50%", "-20%", "~same"])
  end

  it "measure the sides in turn" do
    order = []
    results = Driver.rounds(2, %w[before after]) { |side| order.push(side).size }
    expect([order, results]).to eq([%w[before after before after], { "before" => [1, 3], "after" => [2, 4] }])
  end

  it "take a number of runs from the environment" do
    stub_const("ENV", { "RUNS" => "5", "NONE" => "0", "TEXT" => "many" })
    expect([Driver.runs("RUNS", 3), Driver.runs("UNSET", 3)]).to eq([5, 3])
    %w[NONE TEXT].each { |name| expect { Driver.runs(name, 3) }.to raise_error(ArgumentError, "#{name} must be a positive integer") }
  end

  it "measure every request on both apps, and report them side by side" do
    results = Driver.rounds(1, %w[adornment-api Roda]) do |side|
      worker("requests.rb", "IMPL" => side.downcase, "TIME" => "0.001", "WARMUP" => "0.001")
    end
    expect(Driver.different_answers(results)).to be_empty
    expect(results.values.flatten.flat_map { |result| result["results"].values }).to all(include("ips" => be_positive, "allocations" => be_positive))
    expect(Driver.requests_table(results).lines.size).to eq(BenchCases::ALL.size + 2)
    expect(Driver.heading("Requests", results)).to include("- adornment-api: rack #{Rack.release}, ", "adornment-api #{R::VERSION}", "- Roda: rack #{Rack.release}, roda ")

    results["Roda"].first["checks"]["GET /ping (no parameters)"] = "another"
    expect(Driver.different_answers(results)).to eq(["GET /ping (no parameters)"])
  end

  it "measure how an app boots" do
    %w[shop endpoints-200].each do |app|
      expect(worker("boot.rb", "BOOT_APP" => app))
        .to include("require_ms" => be_positive, "define_ms" => be_positive, "build_ms" => be_positive, "objects" => be_positive,
                    "bytes" => be_positive, "rss_mb" => be_positive, "openapi" => /\A\h{16}\z/)
    end
    expect { worker("boot.rb", "BOOT_APP" => "other") }.to raise_error(/BOOT_APP must be shop or endpoints-200, got other/)
  end
end
