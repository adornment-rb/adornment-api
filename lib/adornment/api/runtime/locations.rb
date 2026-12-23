# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # Where in the request an error is about, independent of how a renderer shows it.
      #
      # @!attribute [r] in
      #   @return [Symbol] :body, :query, :header, :path or :cookie
      # @!attribute [r] path
      #   @return [Array<String, Integer>] on the wire: a body's member names and indexes
      #     (`["order", "tags", 2]`; `[]` is the whole body), or the parameter's name
      Location = Data.define(:in, :path)

      # Resolves an error's `source` (an input path in the action's terms: a parameter name, then
      # field names and indexes, `[:order, :address, :city]`) into a {Location}, from the
      # operation's parameters: their wire names, embedding, and the fields of their models. A
      # path that names no input is nil: a location is never guessed. Built with its handler;
      # used on the error path only.
      class PointerResolver
        # The first element of a validation error's `loc` => its source.
        LOC_IN = { "body" => :body, "query" => :query, "header" => :header, "path" => :path, "cookie" => :cookie }.freeze

        KEYED = lambda do |param, rest|
          if param.fields # a model read field by field: its fields are the parameters
            named = param.adapter.is_a?(ModelAdapter) && STEPS[:dto].call({ class: param.adapter.model }, rest.first, param.adapter.casing)
            name = named ? named[0] : rest.first.to_s
            field = rest.size == 1 && param.fields.find { |f| f.name.to_s == name }
            next field && Location.new(in: param.kind, path: [field.wire].freeze)
          end
          next nil unless rest.empty? || (param.list && rest.size == 1 && rest.first.is_a?(Integer))

          Location.new(in: param.kind, path: [param.key].freeze)
        end

        # Parameter kind => `call(param, rest)`: the location of `rest` inside the parameter.
        KINDS = {
          path: -> (param, rest) { Location.new(in: :path, path: [param.key].freeze) if rest.empty? },
          query: KEYED, header: KEYED, cookie: KEYED,
          form: -> (param, rest) { Location.new(in: :body, path: [param.key].freeze) if rest.empty? },
          body: lambda do |param, rest|
            prefix = param.embedded ? [param.key] : []
            adapter = param.adapter
            walked = if adapter.is_a?(JSONAPI::RequestAdapter) then adapter.locate(rest)
                     elsif adapter.is_a?(ModelAdapter) then PointerResolver.walk({ kind: :dto, class: adapter.model }, rest, adapter.casing)
                     elsif rest.empty? then []
                     end
            walked && Location.new(in: :body, path: (prefix + walked).freeze)
          end
        }.freeze

        # IR type node kind => `call(node, segment, casing)`: [the segment's wire name, its node], or
        # nil. A field is named by its Ruby name or its key, and written in the casing (nil: declared).
        STEPS = {
          dto: lambda do |node, segment, casing = nil|
            field = (segment.is_a?(Symbol) || segment.is_a?(String)) && node[:class].schema[:fields].find { |f| f[:name] == segment.to_sym || Model::IR.step(f) == segment.to_sym }
            field && [Model::Casing.key(node[:class], field, casing), field[:type]]
          end,
          list: -> (node, segment, _casing = nil) { [segment, node[:item]] if segment.is_a?(Integer) },
          map: lambda do |node, segment, casing = nil|
            next unless segment.is_a?(Symbol) || segment.is_a?(String)

            [casing ? Model::Casing.write_key(segment, casing) : segment.to_s, node[:value]]
          end
        }.freeze

        # @param node [Hash] an IR type node
        # @param segments [Array]
        # @param casing [Symbol, nil] the casing of the input (nil: the declared names)
        # @return [Array<String, Integer>, nil] the wire path, or nil when a segment is not there
        def self.walk(node, segments, casing = nil)
          segments.each_with_object([]) do |segment, out|
            step = STEPS[node[:kind]]&.call(node, segment, casing) or return nil
            out << step[0]
            node = step[1]
          end
        end

        # @param loc [Array] an {ErrorDetail}'s `loc` (`["body", "qty"]`, `["query", "page"]`), which
        #   is on the wire already
        # @return [Location, nil]
        def self.of_detail(loc)
          kind = LOC_IN[loc.first]
          kind && Location.new(in: kind, path: loc.drop(1).freeze)
        end

        # @param params [Array<Param>] the operation's parameters, the action's first
        def initialize(params)
          @params = params.each_with_object({}) { |param, out| out[param.name] ||= param }.freeze
          freeze
        end

        # @param path [Array<Symbol, String, Integer>, nil]
        # @return [Location, nil]
        def call(path)
          return nil if path.nil? || path.empty?

          param = @params[path.first.to_sym] or return nil
          KINDS[param.kind]&.call(param, path.drop(1))
        end

        NONE = new([])
      end

      # What a renderer may read about the request an error answers: where its `source` and its
      # validation errors are, and whether the request body has a value there. Built per error.
      class ErrorContext
        UNREAD = Object.new.freeze
        # Parsed JSON container class => how one segment reads into it ({MISSING}: not there).
        DIG = {
          Hash => -> (value, segment) { value.fetch(segment.to_s, MISSING) },
          Array => -> (value, segment) { segment.is_a?(Integer) ? value.fetch(segment, MISSING) : MISSING }
        }.freeze

        # @return [Hash] the Rack env
        attr_reader :env

        def initialize(env, resolver = PointerResolver::NONE)
          @env = env
          @resolver = resolver
          @body = UNREAD
        end

        # @param source [Array, nil] an error's `source`
        # @return [Location, nil]
        def location(source) = @resolver.call(source)

        # @param loc [Array] an {ErrorDetail}'s `loc`
        # @return [Location, nil]
        def detail_location(loc) = PointerResolver.of_detail(loc)

        # @param location [Location] a body location
        # @return [Boolean] whether the request's JSON body has a value at `location` (false when
        #   the operation never read the body)
        def in_body?(location)
          value = body
          location.path.each do |segment|
            dig = DIG[value.class] or return false
            value = dig.call(value, segment)
          end
          !value.equal?(MISSING)
        end

        private

        def body
          return @body unless @body.equal?(UNREAD)

          text = @env[Sources::BODY_KEY]
          @body = text && !text.strip.empty? && !Scan.long_number?(text) ? JSON.parse(text) : MISSING
        rescue JSON::ParserError
          @body = MISSING
        end
      end
    end
  end
end
