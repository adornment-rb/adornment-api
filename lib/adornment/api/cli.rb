# frozen_string_literal: true

require "optparse"
require_relative "../api"

module Adornment
  module API
    # The `adorn` command (exe/adorn). `require "adornment/api"` does not load it: an app that runs
    # needs none of it.
    # @api private
    class CLI
      # A mistake in the command line, or what keeps the command from its work. Printed as one line.
      class Error < StandardError; end

      USAGE = <<~TEXT
        Usage:
          adorn new NAME                           a new app, in the folder NAME
          adorn generate resource NAME FIELD...    routes, their models, error, repository and spec
          adorn generate model NAME FIELD...       a model
          adorn routes                             the app's operations
          adorn endpoint NAME[#ACTION]             what an endpoint takes, answers and requires

        FIELD is a name, a colon and what follows `Field` in a model. Quote it when it has spaces or brackets:
          adorn generate resource book title:String 'price:Float, gt: 0' 'tags:List[String], default: []'

        Options:
      TEXT

      # @param argv [Array<String>]
      # @param dir [String] the app's folder
      # @return [Integer] the exit status
      def self.run(argv, dir: Dir.pwd, out: $stdout, err: $stderr)
        new(dir, out).run(argv)
        0
      rescue Error, OptionParser::ParseError, RegistryError => e
        err.puts "adorn: #{e.message}"
        1
      end

      # @return [String] a name as a key of a Hash literal: `name:`, `"first-name":`
      def self.key(name) = "#{name.match?(/\A[a-zA-Z_]\w*\z/) ? name : name.inspect}:"

      def initialize(dir, out)
        @dir = dir
        @out = out
        @options = {}
        @parser = OptionParser.new(USAGE) do |parser|
          parser.on("--pretend", "Say what would be written, and write nothing")
          parser.on("--plural WORD", "The plural of a resource's NAME, when it is not a regular one")
          parser.on("-h", "--help", "Show this text")
        end
      end

      def run(argv)
        arguments = @parser.parse(argv.map { |text| String.new(text, encoding: Encoding::UTF_8) }, into: @options)
        return @out.puts(@parser.help) if arguments.empty? || @options[:help]

        case arguments
        in ["new", name] then generator.app(name)
        in ["generate", "resource", name, _, *] then generator.resource(name, arguments.drop(3), @options[:plural])
        in ["generate", "model", name, _, *] then generator.model(name, arguments.drop(3))
        in ["routes"] then inspector.routes
        in ["endpoint", name] then inspector.endpoint(name)
        else raise Error, "cannot read `#{arguments.join(' ')}`: see adorn --help"
        end
      end

      private

      def generator
        require_relative "cli/generator"
        Generator.new(@dir, @out, pretend: @options[:pretend])
      end

      def inspector
        require_relative "cli/inspector"
        Inspector.new(@dir, @out)
      end
    end
  end
end
