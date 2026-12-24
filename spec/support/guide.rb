# frozen_string_literal: true

require "json_schemer"
require "openssl"
require "shellwords"

# A guide in docs/ runs as shown, in its order. A `ruby` block is evaluated; the endpoints it
# defines make the app of the blocks after it, unless it defines an app, and its value is what a
# `# =>` comment says. Each `curl` line of a `bash` block is sent to that app and answers what its
# comment says, on the same line or on the next one. A `json` block is a part of that app's
# document: `documented(app, name)`, which the including group defines, finds the part a name
# stands for.
RSpec.shared_examples "a guide that runs" do |file, at_least:|
  let(:path) { File.expand_path("../../#{file}", __dir__) }
  let(:text) { File.read(path, encoding: "UTF-8") }
  # [language, code, the line it starts on], in the order of the document
  let(:blocks) do
    text.to_enum(:scan, /^```(ruby|bash|json)\n(.*?)^```$/m).map { [Regexp.last_match(1), Regexp.last_match(2), Regexp.last_match.pre_match.count("\n") + 2] }
  end
  let(:guide) { stub_const("Guide", Module.new) }

  # The app of a `ruby` block, strict: an error the block does not declare would raise. Yields what
  # a `# =>` comment says and the block's value.
  def app_of(code, line)
    known = guide.constants
    value = guide.module_eval(code, path, line)
    yield code[/# => (.+)$/, 1], value.inspect if block_given? && code.include?("# => ")
    made = (guide.constants - known).map { |name| guide.const_get(name) }.grep(Class)
    app = made.reverse.find { |klass| klass < R::App }
    endpoints = made.select { |klass| klass.include?(R::Endpoint) }
    app ||= Class.new(R::App) { mount(*endpoints) } unless endpoints.empty?
    app && Class.new(app[strict: true]).new
  end

  # The part of curl the guides use, as a Rack request.
  def curl(app, command)
    words = Shellwords.split(command).drop(1)
    env = {}
    verb = url = nil
    until words.empty?
      case word = words.shift
      when "-X" then verb = words.shift
      when "-u" then env["HTTP_AUTHORIZATION"] = "Basic #{[words.shift].pack('m0')}"
      when "-b" then env["HTTP_COOKIE"] = words.shift
      when "-H"
        name, value = words.shift.split(": ", 2)
        env["HTTP_#{name.upcase.tr('-', '_')}"] = value
      when "-d"
        env[:input] = [env[:input], words.shift].compact.join("&")
        env["CONTENT_TYPE"] = "application/x-www-form-urlencoded"
      when "--json"
        env[:input] = words.shift
        env["CONTENT_TYPE"] = "application/json"
      when "--cert" then words.shift && env["puma.peercert"] = certificate # as Puma does
      when "--key", "--cacert" then words.shift
      else url = word
      end
    end
    Rack::MockRequest.new(app).request(verb || (env[:input] ? "POST" : "GET"), url[%r{\Ahttps?://.*}] || "http://#{url}", env)
  end

  def certificate = OpenSSL::X509::Certificate.new.tap { |made| made.subject = OpenSSL::X509::Name.parse("/CN=billing") }

  # What a comment says of an answer: `401  WWW-Authenticate: Bearer`, `200  {"caller":"ann"}` or `204`.
  def said(response, expected)
    case expected
    when /\A\d+\z/ then response.status.to_s
    when /\A\d+  ([A-Z][A-Za-z-]+): / then "#{response.status}  #{Regexp.last_match(1)}: #{response.headers[Regexp.last_match(1).downcase]}"
    else "#{response.status}  #{response.body}"
    end
  end

  # [the line in the block, command, what it answers] of each request of a `bash` block
  def requests(code)
    code.lines(chomp: true).each_with_index.reject { |line, _| line.start_with?("# ") }.map do |command, i|
      following = code.lines(chomp: true)[i + 1]
      request, answer = command.split(/\s+# (?=\d{3}(?:  |\z))/, 2)
      [i, request, answer || following&.delete_prefix("# ")]
    end
  end

  it "runs, answers and documents what it shows" do
    app = nil
    shown = Hash.new(0)
    wrong = []
    check = -> (line, shows, is) { wrong << "#{file}:#{line} shows #{shows}, is #{is}" unless shows == is }
    blocks.each do |language, code, line|
      case language
      when "ruby" then app = app_of(code, line) { |shows, is| check.call(line, shows, is) } || app unless code.start_with?("# config/")
      when "bash" then requests(code).each { |i, request, answer| check.call(line + i, answer, said(curl(app, request), answer.to_s)) }
      when "json" then JSON.parse(code).each { |name, part| check.call(line, { name => part }, { name => documented(app, name) }) }
      end
      shown[language] += 1
    end
    expect(wrong).to eq([])
    expect(shown.values.min).to be >= at_least # the blocks are found
  end

  it "links to headings it has" do
    headings = text.scan(/^\#{2,3} (.+)$/).flatten.map { |heading| heading.downcase.gsub(/[^a-z0-9 _-]/, "").tr(" ", "-") }
    links = text.scan(/\]\(#([^)]+)\)/).flatten.uniq
    expect(links - headings).to eq([])
  end
end
