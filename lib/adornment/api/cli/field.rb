# frozen_string_literal: true

module Adornment
  module API
    class CLI
      # A field on the command line, `price:Float, gt: 0`: its name, and what follows `Field` in a model.
      # It is declared in a model class here, so a mistake is reported in the model's own words before
      # anything is written.
      # @api private
      class Field
        # JSON Schema `format` => a value that has it.
        DATES = { "date-time" => "2026-01-01T00:00:00Z", "date" => "2026-01-01" }.freeze

        # @return [String]
        attr_reader :name
        # @return [String] `Float, gt: 0`
        attr_reader :source
        # @return [String] its name in JSON
        attr_reader :key

        # @param text [String]
        # @param models [String] the folder of the app's models, which the field may name
        def initialize(text, models)
          @name, _, source = text.partition(":")
          @source = source.strip
          unless @name.match?(/\A[a-z_]\w*\z/) && !@source.empty?
            raise Error, "#{text.inspect} is not a field: write name:Type, as in title:String or 'price:Float, gt: 0'"
          end

          @type, *@settings = parse
          @model = declare(models)
          @key, @schema = @model.json_schema(mode: :input)["properties"].first
        end

        # @return [String] the field of a response: the type, and what is not a rule for a request
        def response
          kept = @settings.select { |name, _, value| %w[key title description deprecated].include?(name) || (name == "default" && value == "Unset") }
          [@type, *kept.map { |_, text, _| text }].join(", ")
        end

        # @return [String] the field of a partial update: left out, it is Unset
        def update = [@type, *@settings.filter_map { |name, text, _| text unless name == "default" }, "default: Unset"].join(", ")

        def required? = @model.json_schema(mode: :input).key?("required")

        # @return [String] the field in a request that fits, as the source of a Hash: `price: 1`
        # @raise [Error] when no value is known to fit
        def sample
          value = example
          if @model.validate(@key => value).is_a?(Model::Failure)
            raise Error, "#{@name}: the spec needs a value that fits, add one: '#{@name}:#{@source}, examples: [...]'"
          end

          "#{CLI.key(@key)} #{value.inspect}"
        end

        private

        # @return [Array<String, Array(String, String, String)>] the source of the type, then each setting: its name, its
        #   source and the source of its value
        def parse
          result = Prism.parse("Field #{@source}")
          call, *more = result.value.statements.body
          arguments = call.arguments.arguments if result.success? && more.empty? && call.is_a?(Prism::CallNode) && call.name == :Field
          raise Error, "#{@name}: cannot read `#{@source}` as what follows Field" unless arguments

          type, settings = arguments
          raise Error, "#{@name}: cannot read `#{@source}` as what follows Field" unless !settings || named?(settings)

          [type.slice, *settings&.elements&.map { |pair| [pair.key.unescaped, pair.slice, pair.value.slice] }]
        end

        # @return [Boolean] whether these are settings with a name each: `gt: 0`, `"key": "isbn-13"`
        def named?(node)
          node.is_a?(Prism::KeywordHashNode) && node.elements.all? { |pair| pair.is_a?(Prism::AssocNode) && pair.key.is_a?(Prism::SymbolNode) }
        end

        # The field in a class of its own. A class of the app is not loaded: an empty model stands for it.
        def declare(models, stand_ins = {})
          model = Class.new { include Model[] }
          stand_ins.each { |name, klass| model.const_set(name, klass) }
          model.class_eval("Field #{@source}\nattr_reader :#{@name}\n", @name, 1) # rubocop:disable Style/EvalWithLocation
          model.json_schema(mode: :input)
          model
        rescue NameError => e
          raise Error, "#{@name}: #{unknown(e)}" if stand_ins.key?(e.name) || !File.file?(File.join(models, "#{Casing.convert(e.name, :snake)}.rb"))

          declare(models, { **stand_ins, e.name => Class.new { include Model[] } })
        rescue StandardError => e
          raise Error, "#{@name}: #{e.message.delete_prefix("#{@name}:1: ")}"
        end

        def unknown(error)
          type = error.name.to_s.capitalize
          return "there is no type #{error.name}: did you mean #{type}?" if %w[String Integer Float Boolean Time Date Symbol Any].include?(type)

          "there is no type #{error.name}, here or in #{MODELS}/"
        end

        def example
          return @schema["examples"].first if @schema.key?("examples")
          return @schema["enum"].first if @schema.key?("enum")

          case Array(@schema["type"])
          in [*, "null"] | [] then nil
          in ["integer" | "number", *] then @schema["minimum"] || ((@schema["exclusiveMinimum"] || 0) + 1)
          in ["boolean", *] then true
          in ["array", *] then []
          in ["object", *] then {}
          else DATES[@schema["format"]] || "text".ljust(@schema["minLength"].to_i, "x")[...@schema["maxLength"]]
          end
        end
      end
    end
  end
end
