# frozen_string_literal: true

require_relative "schema_text"

module Adornment
  module API
    class CLI
      # `adorn routes` and `adorn endpoint`: what the built app says of itself. An operation is described
      # from its OpenAPI document, so what its dependencies read, raise and require is in it too.
      # @api private
      class Inspector
        # A column is no wider: what is longer runs on.
        WIDEST = 70

        def initialize(dir, out)
          @dir = dir
          @out = out
        end

        def routes
          rows = operations.map { |_, operation| [operation.verb, operation.template.openapi, operation.label] }
          print_table(rows, "")
        end

        # @param name [String] `ItemsRoutes`, `Shop::ItemsRoutes` or `items` (`ItemsEndpoint` too), and `#show` for one action
        def endpoint(name)
          klass, action = name.split("#", 2)
          wanted = [klass, *%w[Routes Endpoint].map { |suffix| "#{Casing.convert(klass, :pascal)}#{suffix}" }]
          found = operations.select do |_, operation|
            full = operation.endpoint.name.to_s
            wanted.intersect?([full, full.split("::").last]) && [nil, operation.method_name.to_s].include?(action)
          end
          raise Error, "no endpoint #{name}: adorn routes lists them" if found.empty?

          found.each_with_index do |(app, operation), i|
            @out.puts if i.positive?
            describe(operation, app.config)
          end
        end

        private

        # @return [Array<(Class, Runtime::Handler)>] every operation of the apps config.ru loads
        def operations
          file = File.join(@dir, "config.ru")
          raise Error, "no config.ru here: run it in the app's folder" unless File.file?(file)

          before = apps(App)
          Dir.chdir(@dir) { ::Rack::Builder.parse_file(file) }
          loaded = apps(App) - before
          raise Error, "config.ru loads no app class" if loaded.empty?

          loaded.flat_map { |app| app.new.operations.map { |operation| [app, operation] } }
        end

        # The named app classes that mount something, without those that only others build on.
        def apps(parent)
          parent.subclasses.flat_map do |klass|
            below = apps(klass)
            below.empty? && klass.name && klass.mounts.any? ? [klass] : below
          end
        end

        def describe(operation, config)
          document = OpenAPI::Generator.new([operation], info: {}, renderer: config.renderer, casing: config.casing_style).document
          @text = SchemaText.new(document["components"]["schemas"])
          said = document["paths"].values.first.values.first
          responses = said["responses"]
          @out.puts "#{operation.verb} #{operation.template.openapi}  #{operation.label}  #{location(operation)}"
          said.values_at("summary", "description").compact.each { |text| @out.puts "  #{text.gsub("\n", "\n  ")}" }
          section("Security", security(said, document))
          input(said)
          @out.puts "  Output"
          responses.slice(*operation.statuses.map(&:to_s)).each { |status, response| output(status, response) }
          section("Errors", errors(operation, responses))
          section("Dependencies", operation.plan.dependencies.map { |klass| [klass.name] })
        end

        def location(operation)
          file, line = operation.endpoint.instance_method(operation.method_name).source_location
          "#{file.delete_prefix("#{File.realpath(@dir)}/")}:#{line}"
        end

        # Each way in is a row; `and` joins the schemes a request needs together.
        def security(said, document)
          said.fetch("security", [{}]).map do |schemes|
            next ["none"] if schemes.empty?

            names = schemes.map { |name, scopes| scopes.empty? ? name : "#{name} (#{scopes.join(', ')})" }
            schemas = document["components"]["securitySchemes"].values_at(*schemes.keys)
            kinds = schemas.map { |scheme| scheme.values_at("type", "scheme", "in", "name").compact.join(" ") }
            [names.join(" and "), kinds.join(" and ")]
          end
        end

        def input(said)
          parameters = said.fetch("parameters", []).group_by { |each| each["in"] }
          body = said["requestBody"]
          @out.puts "  Input" if parameters.any? || body
          parameters.each { |place, all| print_schema([place], together(all)) }
          body&.fetch("content")&.each do |type, content|
            schema = content["schema"]
            print_schema(["body", type, body["description"] || @text.resolve(schema)["description"]], schema)
          end
        end

        # @return [Hash] the schema of an object with the parameters as its fields
        def together(parameters)
          { "type" => "object", "required" => parameters.select { |each| each["required"] }.map { |each| each["name"] },
            "properties" => parameters.to_h { |each| [each["name"], { **each["schema"], **each.slice("description") }] } }
        end

        def output(status, response)
          return print_table([[status, "no body", about(response)]], "    ") unless response.key?("content")

          response["content"].each do |type, content|
            print_schema([status, type, about(response)], content["schema"])
          end
        end

        def errors(operation, responses)
          declared = operation.errors.keys.group_by { |klass| klass.status.to_s }
          responses.reject { |status, _| operation.statuses.include?(status.to_i) && !declared.key?(status) }
                   .map { |status, response| [status, declared[status]&.map(&:name)&.join(", ") || "built in", about(response)] }
        end

        def about(response) = [response["description"], *("(#{response['headers'].keys.join(', ')})" if response.key?("headers"))].join(" ")

        def section(title, rows)
          return if rows.empty?

          @out.puts "  #{title}"
          print_table(rows, "    ")
        end

        def print_schema(row, schema)
          print_table([row], "    ")
          print_table(@text.lines(schema), "      ")
        end

        def print_table(rows, indent)
          rows = rows.map { |row| row.map { |cell| cell.to_s.gsub(/\s*\n\s*/, " ") } }
          widths = Array.new(rows.map(&:size).max) { |i| rows.map { |row| row[i].to_s.size }.max.clamp(..WIDEST) }
          rows.each { |row| @out.puts((indent + row.zip(widths).map { |cell, width| cell.ljust(width) }.join("  ")).rstrip) }
        end
      end
    end
  end
end
