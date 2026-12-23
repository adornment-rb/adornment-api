# frozen_string_literal: true

module Adornment
  module API
    # Route templates: `/offices/{office_id}/services`. Templates are untyped; each `{name}` is a
    # `Path[T]` parameter of the action (or of a dependency), which casts and validates it.
    module RouteTemplate
      PARAM = /\A\{(?<name>[a-z_][A-Za-z0-9_]*)\}\z/
      TYPED = /\A\{[a-z_][A-Za-z0-9_]*:[A-Za-z]+\}\z/

      # @!attribute [r] kind
      #   @return [:static, :param]
      Segment = Data.define(:kind, :value)

      # @!attribute [r] key
      #   @return [String] identity for conflicts: `/items/{}`
      # @!attribute [r] openapi
      #   @return [String] `/items/{id}`
      Template = Data.define(:source, :segments, :param_names, :key, :openapi)

      class << self
        # @param source [String]
        # @return [Template]
        # @raise [ArgumentError]
        def parse(source)
          unless source.is_a?(String) && source.start_with?("/")
            raise ArgumentError, "route path must be a String starting with /, got #{source.inspect}"
          end

          segments = source.split("/").reject(&:empty?).map { |text| segment(text, source) }.freeze
          names = segments.select { |s| s.kind == :param }.map(&:value).freeze
          dup = names.find { |n| names.count(n) > 1 }
          raise ArgumentError, "parameter #{dup.inspect} appears twice in #{source.inspect}" if dup

          Template.new(source: source.dup.freeze, segments: segments, param_names: names,
                       key: render(segments) { "{}" }, openapi: render(segments) { |s| "{#{s.value}}" })
        end

        def segment(text, source)
          match = PARAM.match(text)
          return Segment.new(kind: :param, value: match[:name].to_sym) if match
          if TYPED.match?(text)
            raise ArgumentError, "typed templates are not supported: write {#{text[1...text.index(':')]}} " \
                                 "and declare the type with Params, e.g. Params id: Path[Integer]"
          end
          raise ArgumentError, "invalid segment #{text.inspect} in #{source.inspect}: use {name}" if text.match?(/[{}]/)

          Segment.new(kind: :static, value: text.freeze)
        end

        def render(segments)
          "/#{segments.map { |s| s.kind == :static ? s.value : yield(s) }.join('/')}".freeze
        end
      end
    end

    module Runtime
      # Routing, built once.
      #
      # - Routes without parameters are in an exact `verb => path => [handler, []]` table: a hit is
      #   one Hash lookup and allocates nothing.
      # - Everything else walks a frozen segment trie. Static children are tried first, then the
      #   parameter child. Raw segment values are pushed onto one Array and popped on
      #   backtracking; `Path[T]` parameters cast them later.
      # - HEAD falls back to GET (resolved when the router is built). The 405 `Allow` list is
      #   computed only after a miss.
      class Router
        FALLBACKS = { "HEAD" => "GET" }.freeze
        NO_VALUES = [].freeze
        SLASH = "/"
        EMPTY = ""

        # One trie node.
        class Node
          attr_reader :static, :param, :handlers

          def initialize
            @static = {}
            @param = nil
            @handlers = {}
          end

          def child(segment)
            return @static[segment.value] ||= Node.new if segment.kind == :static

            @param ||= Node.new # rubocop:disable Naming/MemoizedInstanceVariableName -- the parameter child
          end

          def finalize
            FALLBACKS.each { |verb, target| @handlers[verb] ||= @handlers[target] if @handlers[target] }
            @static.each_value(&:finalize)
            @param&.finalize
            @static.freeze
            @handlers.freeze
            freeze
          end
        end

        # @param handlers [Array<Handler>]
        def initialize(handlers)
          @root = Node.new
          exact = Hash.new { |h, verb| h[verb] = {} }
          handlers.each do |handler|
            template = handler.template
            node = template.segments.reduce(@root) { |n, segment| n.child(segment) }
            node.handlers[handler.verb] = handler
            exact[handler.verb][template.openapi] = [handler, NO_VALUES].freeze if template.param_names.empty?
          end
          FALLBACKS.each { |verb, target| exact[verb] = exact[target].merge(exact[verb]) if exact.key?(target) }
          @exact = exact.to_h { |verb, table| [verb, table.freeze] }.freeze
          @root.finalize
          freeze
        end

        # @return [Array(Handler, Array<String>)] the handler and the raw path values
        # @return [Array(nil, Array<String>)] no handler for this verb: the allowed verbs (405)
        # @return [nil] no route for this path (404)
        def match(verb, path)
          hit = @exact[verb]&.[](path)
          return hit if hit

          segments = segments_of(path)
          values = []
          handler = search(@root, segments, 0, values, verb)
          return [handler, values] if handler

          allowed = []
          collect_allowed(@root, segments, 0, allowed)
          allowed.empty? ? nil : [nil, allowed.uniq.sort!]
        end

        # @return [Array<Array<String>>] the `Allow` list of every path that has routes (sorted
        #   verbs, HEAD included where GET is), for responses rendered when the app is built
        def allowed_sets
          sets = []
          pending = [@root]
          until pending.empty?
            node = pending.pop
            sets << node.handlers.keys.sort.freeze unless node.handlers.empty?
            pending.concat(node.static.values)
            pending << node.param if node.param
          end
          sets.uniq.freeze
        end

        private

        # The path's segments as text. A server passes the path as bytes; a route and a `Path` value
        # are UTF-8, whether the request wrote a letter as its bytes or percent-encoded them.
        def segments_of(path)
          segments = path.split(SLASH)
          segments.shift if segments.first == EMPTY
          segments.reject!(&:empty?) if segments.include?(EMPTY)
          segments.map! { |s| ::Rack::Utils.unescape_path(s) } if path.include?("%")
          segments.each { |s| s.force_encoding(Encoding::UTF_8) } unless path.encoding == Encoding::UTF_8 && !path.include?("%")
          segments
        end

        def search(node, segments, index, values, verb)
          return node.handlers[verb] if index == segments.size

          segment = segments[index]
          static = node.static[segment]
          if static
            handler = search(static, segments, index + 1, values, verb)
            return handler if handler
          end
          return nil unless node.param

          values << segment
          handler = search(node.param, segments, index + 1, values, verb)
          return handler if handler

          values.pop
          nil
        end

        def collect_allowed(node, segments, index, allowed)
          return allowed.concat(node.handlers.keys) if index == segments.size

          static = node.static[segments[index]]
          collect_allowed(static, segments, index + 1, allowed) if static
          collect_allowed(node.param, segments, index + 1, allowed) if node.param
        end
      end
    end
  end
end
