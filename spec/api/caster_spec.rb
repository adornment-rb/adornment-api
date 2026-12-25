# frozen_string_literal: true

# Caster#try answers valid scalars and lists of scalars without building the TypeAdapter's model
# instance. It must agree with the adapter: whatever it decides is exactly what the adapter
# returns (value, class, frozenness, identity); everything else is left to the adapter.
module CasterSpec
  M = Adornment::Model

  RSpec.describe R::Caster do
    UNDECIDED = R::Caster::UNDECIDED

    CASTERS = {
      "Integer" => [Integer],
      "Integer le: 100" => [Integer, { le: 100 }],
      "Integer gt: 0, lt: 10" => [Integer, { gt: 0, lt: 10 }],
      "Integer ge: -1.5" => [Integer, { ge: -1.5 }],
      "Integer in:" => [Integer, { in: [1, 2, 3] }],
      "Float" => [Float],
      "Float ge: 0, le: 1e3" => [Float, { ge: 0, le: 1e3 }],
      "String" => [String],
      "String min_length: 2, max_length: 3" => [String, { min_length: 2, max_length: 3 }],
      "String in:" => [String, { in: %w[a bc] }],
      "String pattern:" => [String, { pattern: /\A[a-z]+\z/ }],
      "Boolean" => [M::Boolean],
      "Optional[String]" => [M::Optional[String]],
      "Optional[Integer]" => [M::Optional[Integer]],
      "List[String]" => [M::List[String]],
      "List[Integer]" => [M::List[Integer]],
      "List[Integer, gt: 0], max_items: 2" => [M::List[Integer, gt: 0], { max_items: 2 }],
      "List[Float], min_items: 1" => [M::List[Float], { min_items: 1 }],
      "List[Boolean]" => [M::List[M::Boolean]],
      "List[Optional[String]]" => [M::List[M::Optional[String]]],
      "List[List[String]]" => [M::List[M::List[String]]]
    }.transform_values { |(type, constraints)| R::Caster.new(type, **(constraints || {})) }.freeze

    text = Class.new(String)
    list = Class.new(Array)
    FIXED = [
      0, 1, -5, 3, 100, 101, 2**70, 1.0, 1.5, -0.0, 0.5, 1e3, -Float::INFINITY, Float::INFINITY, Float::NAN, Rational(1, 2),
      "0", "1", "3", "+3", "-3", " 3", "3 ", "1_000", "0x1A", "1.5", "1e3", ".5", "5.", "-.5e-2", "1e400", "nan", "inf",
      "", "a", "bc", "abc", "Abc", "true", "TRUE", "yes", "Off", "t", "N", "2", "é", "éé", (+"\xff").force_encoding("BINARY"),
      (+"\xff").force_encoding("UTF-8"), "ab".encode("UTF-16LE"), "é".encode("ISO-8859-1"), "ab".encode("ISO-8859-1"),
      "frozen", +"thawed", text.new("sub"), text.new("12"), :sym, :"12", nil, true, false, Object.new,
      [], %w[a b], [+"a", "bc"], %w[1 2], ["1", 2], [1, 2, 3], [0], [1.5], ["x"], [nil], ["a", nil], [true, "off"],
      [["a"]], [:a], %w[a b].freeze, list.new(["a"]), [text.new("s")], { "a" => 1 }
    ].freeze
    ALPHABET = ["0", "1", "9", "+", "-", ".", "e", "E", " ", "_", "a", "t", "é", " ", "\n"].freeze

    def self.random_values(count)
      random = Random.new(20_261_025)
      Array.new(count) do
        string = Array.new(random.rand(0..5)) { ALPHABET.sample(random: random) }.join
        case random.rand(4)
        when 0 then string
        when 1 then +string
        when 2 then Array.new(random.rand(0..3)) { Array.new(random.rand(0..3)) { ALPHABET.sample(random: random) }.join }
        else random.rand(-200..200) * [1, 0.5, 0.25].sample(random: random)
        end
      end
    end

    def same?(fast, slow)
      return false unless fast.instance_of?(slow.class) && fast == slow && fast.frozen? == slow.frozen?
      return true unless fast.is_a?(Array)

      fast.zip(slow).all? { |a, b| same?(a, b) }
    end

    CASTERS.each do |label, caster|
      it "decides only what the adapter accepts, exactly as it returns it: #{label}" do
        decided = 0
        (FIXED + self.class.random_values(1500)).each do |value|
          fast = caster.try(value)
          next if fast.equal?(UNDECIDED)

          decided += 1
          slow = caster.adapter.validate(value)
          expect(slow).not_to be_a(M::Failure), "#{label}: try decided #{value.inspect}, the adapter refuses it"
          expect(same?(fast, slow)).to be(true), "#{label}: #{value.inspect} => #{fast.inspect}, the adapter gives #{slow.inspect}"
          expect(fast.equal?(value)).to eq(slow.equal?(value)), "#{label}: #{value.inspect} identity differs"
          expect(caster.call(value, [], [])).to(satisfy { |cast| same?(cast, slow) })
        end
        expect(decided).to be > 0 unless label.include?("pattern") || label.include?("List[List")
      end
    end

    it "decides the common request values (no model instance for them)" do
      {
        "Integer" => %w[5 -3], "Integer le: 100" => %w[5 100], "Float" => %w[1.5 2], "String" => %w[abc], "Boolean" => %w[true 0],
        "Optional[String]" => %w[abc], "List[String]" => [%w[a c]], "List[Integer]" => [%w[1 2]]
      }.each do |label, values|
        values.each { |value| expect(CASTERS.fetch(label).try(value)).not_to equal(UNDECIDED), "#{label}: #{value.inspect}" }
      end
    end

    it "puts the path it is given before the one of each issue" do
      issues = []
      expect(CASTERS.fetch("List[Integer]").call(%w[1 x], [:ids], issues)).to equal(R::Caster::FAIL)
      expect(issues.map(&:path)).to eq([[:ids, 1]])
    end

    it "leaves pattern:, nested lists, nil and invalid values to the adapter" do
      expect(CASTERS.fetch("String pattern:").try("abc")).to equal(UNDECIDED)
      expect(CASTERS.fetch("Optional[String]").try(nil)).to equal(UNDECIDED)
      expect(CASTERS.fetch("List[List[String]]").try([["a"]])).to equal(UNDECIDED)
      expect(CASTERS.fetch("Integer").try(nil)).to equal(UNDECIDED)
      expect(CASTERS.fetch("Integer le: 100").try("101")).to equal(UNDECIDED)
    end
  end
end
