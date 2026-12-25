# frozen_string_literal: true

defined?(Ruby::Prism) || require("prism")

module Adornment
  module API
    class CLI
      # Ruby's own copy (Ruby 4.1 and later), or the gem that older Rubies ship.
      Prism = (defined?(::Ruby::Prism) && ::Ruby::Prism) || ::Prism # rubocop:disable Naming/ConstantName
      private_constant :Prism

      # The file of the app class (`class ShopApp < Adornment::API::App[...]`), found by reading the
      # source: the app is not loaded, so it need not work yet.
      # @api private
      class AppFile
        SUPERCLASS = /\A(::)?Adornment::API::App\b(?!::)/

        # @return [String] the file's name
        attr_reader :name
        # @return [String] "Shop::ShopApp"
        attr_reader :app
        # @return [String] "Shop"
        attr_reader :namespace

        # @param dir [String] the app's folder
        # @raise [Error] unless its Ruby files have one app class, inside a module
        def self.find(dir)
          found = Dir.glob("*.rb", base: dir).flat_map do |name|
            source = File.read(File.join(dir, name))
            classes(Prism.parse(source).value).map { |node, nesting| new(name, source, node, nesting.join("::")) }
          end
          return found.first if found.one? && found.first.namespace

          raise Error, "needs one app class here, `class ShopApp < Adornment::API::App[...]` in a module, in a .rb file; " \
                       "found #{found.empty? ? 'none' : found.map(&:app).join(', ')}"
        end

        # @return [Array<(Prism::ClassNode, Array<String>)>] every app class under the node, with its full name
        def self.classes(node, nesting = [])
          nesting += [node.constant_path.slice] if node.is_a?(Prism::ModuleNode) || node.is_a?(Prism::ClassNode)
          own = node.is_a?(Prism::ClassNode) && node.superclass&.slice&.match?(SUPERCLASS) ? [[node, nesting]] : []
          own + node.compact_child_nodes.flat_map { |child| classes(child, nesting) }
        end

        def initialize(name, source, node, app)
          @name = name
          @source = source
          @node = node
          @app = app
          @namespace = app[/\A(.+)::/, 1]
        end

        # @return [String] the file's source with the routes mounted, after what is mounted already
        def mount(routes)
          body = @node.body.is_a?(Prism::BeginNode) ? @node.body.statements : @node.body # a class body may have a `rescue`
          last = [*body&.body].reverse.find { |node| node.is_a?(Prism::CallNode) && node.name == :mount }
          column = last ? last.location.start_column : @node.location.start_column + 2
          line = "#{' ' * column}mount #{routes}"
          text = heredocs_end(last || @node.superclass)
          at = text || (last || @node.superclass).location.end_offset
          "#{@source.byteslice(0, at)}#{text ? "#{line}\n" : "\n#{line}"}#{@source.byteslice(at..)}"
        end

        private

        # @return [Integer, nil] where the text of the last heredoc in the node ends: behind the node, on lines of its own
        def heredocs_end(node)
          own = node.closing_loc.end_offset if node.respond_to?(:opening_loc) && node.opening_loc&.slice&.start_with?("<<")
          [own, *node.compact_child_nodes.map { |child| heredocs_end(child) }].compact.max
        end
      end
    end
  end
end
