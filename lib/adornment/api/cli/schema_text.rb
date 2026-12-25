# frozen_string_literal: true

module Adornment
  module API
    class CLI
      # The JSON Schemas of the app's document as Ruby: a model is a Hash of its fields, written out where
      # it is used, and the rest are the types a `Field` has. What a Hash has no place for (constraints,
      # defaults, descriptions) is a comment.
      # @api private
      class SchemaText
        TYPES = { "string" => "String", "integer" => "Integer", "number" => "Float", "boolean" => "Boolean" }.freeze
        FORMATS = { "date-time" => "Time", "date" => "Date", "binary" => "File" }.freeze
        SETTINGS = { "enum" => "in", "exclusiveMinimum" => "gt", "minimum" => "ge", "exclusiveMaximum" => "lt", "maximum" => "le",
                     "minLength" => "min_length", "maxLength" => "max_length", "pattern" => "pattern",
                     "minItems" => "min_items", "maxItems" => "max_items",
                     "minProperties" => "min_entries", "maxProperties" => "max_entries", "default" => "default" }.freeze

        # @param schemas [Hash{String => Hash}] the document's components
        def initialize(schemas)
          @schemas = schemas
        end

        # @return [Array<Array(String, String)>] lines of Ruby, each with its comment or nil
        def lines(schema)
          schema = resolve(schema)
          commented(value(schema, {}.compare_by_identity, "the top-level fields"), settings(schema))
            .map { |code, comments| [code, *("# #{comments.join('; ')}" if comments.any?)] }
        end

        # @return [Hash] the schema with what it refers to; what is written beside the reference counts
        def resolve(schema)
          return schema unless schema.key?("$ref")

          { **@schemas.fetch(schema["$ref"].delete_prefix(OpenAPI::Components::PREFIX)), **schema.except("$ref") }
        end

        private

        # @param above [Hash{Hash => String}] the fields being written out => what to call them
        # @param called [String] what to call the fields of this value
        # @return [Array<Array(String, Array<String>)>] lines of Ruby, each with its comments
        def value(schema, above, called)
          return [[schema["const"].inspect, []]] if schema.key?("const")

          members = schema["anyOf"] || Array(schema["type"]).map { |type| { **schema, "type" => type } }
          null, others = members.partition { |member| member["type"] == "null" }
          parts = others.map { |member| schema.key?("anyOf") ? inner(member, above, called) : single(member, above, called) }
          text = parts.size > 1 ? wrap("AnyOf[", parts, "]") : parts.first || [["Any", []]]
          null.empty? ? text : wrap("Optional[", [text], "]")
        end

        # A value in brackets, where its settings have a place: `List[String, max_length: 30]`.
        def inner(schema, above, called)
          schema = resolve(schema)
          wrap("", [value(schema, above, called)], settings(schema).map { |setting| ", #{setting}" }.join)
        end

        def single(schema, above, called)
          case schema["type"]
          when "array" then wrap("List[", [inner(schema.fetch("items", {}), above, called)], "]")
          when "object" then schema["additionalProperties"].is_a?(Hash) ? map(schema, above, called) : object(schema, above, called)
          when "string" then [[schema.key?("contentMediaType") ? "File" : FORMATS.fetch(schema["format"], "String"), []]]
          else [[TYPES.fetch(schema["type"]), []]]
          end
        end

        def map(schema, above, called)
          values = resolve(schema["additionalProperties"])
          rules = settings(values)
          wrap("{ String => ", [commented(value(values, above, called), rules.any? ? ["each value #{rules.join(', ')}"] : [])], " }")
        end

        # The fields of a model that is inside itself are not written out again.
        def object(schema, above, called)
          properties = schema["properties"]
          return [["Object", []]] unless properties
          return [["Object", ["#{above[properties]} again"]]] if above.key?(properties)

          inside = above.dup.update(properties => called)
          fields = properties.map do |name, property|
            optional = !schema.fetch("required", []).include?(name) && !property.key?("default")
            field(name, resolve(property), optional, inside)
          end
          [["{", []], *fields[...-1].flat_map { |field| wrap("", [field], ",") }, *fields.last, ["}", []]]
        end

        def field(name, schema, optional, above)
          lines = wrap("#{CLI.key(name)} ", [value(schema, above, "the fields of #{name}")], "")
          commented(lines, [*settings(schema), *("optional" if optional)], schema["description"]).map { |code, comments| ["  #{code}", comments] }
        end

        # Puts the parts between two texts, a part after the last line of the one before it.
        def wrap(before, parts, after)
          lines = parts.reduce do |all, part|
            code, comments = all.last
            [*all[...-1], ["#{code}, #{part.first[0]}", comments + part.first[1]], *part.drop(1)]
          end.map(&:dup)
          lines.first[0] = "#{before}#{lines.first[0]}"
          lines.last[0] = "#{lines.last[0]}#{after}"
          lines
        end

        def commented(lines, settings, description = nil)
          code, notes = lines.first
          [[code, [*(settings.join(", ") if settings.any?), *notes, *description]], *lines.drop(1)]
        end

        def settings(schema)
          schema.slice(*SETTINGS.keys).map { |key, value| "#{SETTINGS.fetch(key)}: #{key == 'pattern' ? "/#{value}/" : value.inspect}" }
        end
      end
    end
  end
end
