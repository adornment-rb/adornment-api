# frozen_string_literal: true

require "erb"
require "fileutils"
require_relative "app_file"
require_relative "field"

module Adornment
  module API
    class CLI
      # The folder of an app's models.
      MODELS = "schemas"

      # `adorn new` and `adorn generate`. Every file is made first and then written, so a mistake leaves
      # nothing behind, and no file that is there is overwritten.
      # @api private
      class Generator
        TEMPLATES = File.join(__dir__, "templates")
        UNSET = "A field that is not sent is Unset, and not in `to_h`."
        NO_RUBY = "that name makes no valid Ruby: choose another one"
        # What an endpoint and a model write without a namespace: a class of the app with that name would hide it.
        TAKEN = [*Class.new { include Endpoint[] }.constants, *Class.new { include Model[] }.constants,
                 :Adornment, :String, :Integer, :Float, :Symbol, :Time, :Date, :File].map(&:to_s).freeze

        def initialize(dir, out, pretend:)
          @dir = dir
          @out = out
          @pretend = pretend
        end

        def app(name)
          app = snake(name)
          namespace = Casing.convert(app, :pascal)
          raise Error, "#{namespace} is taken by Ruby or a gem: choose another name" if Object.const_defined?(namespace)

          files = { "Gemfile" => "Gemfile", ".rspec" => "rspec", "config.ru" => "config.ru", "app.rb" => "app.rb", "#{app}_app.rb" => "app_class.rb",
                    "routes/health.rb" => "routes.rb", "spec/spec_helper.rb" => "spec_helper.rb",
                    "spec/routes/health_spec.rb" => "routes_spec.rb" }
          write(files.to_h { |path, template| [File.join(name, path), render("new/#{template}", app: app, namespace: namespace)] })
          @out.puts "", "Next:", "  cd #{name} && bundle install", "  bundle exec rackup  # http://localhost:9292/docs"
        end

        def model(name, fields)
          name = snake(name)
          klass = Casing.convert(name, :pascal)
          raise Error, "#{klass} is taken by Ruby or a gem: choose another name" if TAKEN.include?(klass)

          write("#{MODELS}/#{name}.rb" => declare(name, read(fields), :source))
        end

        def resource(name, fields, plural)
          one = snake(name)
          many = plural ? snake(plural) : pluralize(one)
          raise Error, NO_RUBY unless [one, many].all? { |word| local?(word) }

          fields = read(fields)
          raise Error, "id: the resource has one already" if fields.any? { |field| [field.name, field.key].include?("id") }

          locals = { one: one, many: many, klass: Casing.convert(one, :pascal), routes: "#{Casing.convert(many, :pascal)}Routes",
                     path: "/#{Casing.convert(many, :kebab)}", namespace: app_file.namespace, app: app_file.app,
                     sample: fields.select(&:required?).map(&:sample).join(", ") }
          write({ **models(one, fields),
                  "errors/#{one}_not_found_error.rb" => render("resource/error.rb", **locals),
                  "repositories/#{one}_repository.rb" => render("resource/repository.rb", **locals),
                  "routes/#{many}.rb" => render("resource/routes.rb", **locals),
                  "spec/routes/#{many}_spec.rb" => render("resource/routes_spec.rb", **locals) },
                app_file.name => app_file.mount(locals[:routes]))
        end

        private

        def app_file = @app_file ||= AppFile.find(@dir)

        def read(fields)
          fields = fields.map { |text| Field.new(text, File.join(@dir, MODELS)) }
          twice = %i[name key].flat_map { |part| fields.map(&part).tally.select { |_, count| count > 1 }.keys }
          raise Error, "given twice: #{twice.uniq.join(', ')}" unless twice.empty?

          fields
        end

        def models(one, fields)
          { "#{MODELS}/#{one}_response.rb" => declare("#{one}_response", fields, :response, first: "    Field Integer\n    attr_reader :id\n"),
            "#{MODELS}/create_#{one}_request.rb" => declare("create_#{one}_request", fields, :source, settings: "extra: :forbid"),
            "#{MODELS}/update_#{one}_request.rb" => declare("update_#{one}_request", fields, :update, settings: "extra: :forbid", comment: UNSET) }
        end

        # A model class; `as` is the Field method that says how each one is declared.
        def declare(name, fields, as, first: nil, settings: "", comment: nil)
          body = [first, *fields.map { |field| "    Field #{field.public_send(as)}\n    attr_reader :#{field.name}\n" }].compact.join("\n")
          render("model.rb", namespace: app_file.namespace, klass: Casing.convert(name, :pascal), settings: settings, comment: comment, body: body)
        end

        def render(template, **locals)
          text = ERB.new(File.read(File.join(TEMPLATES, "#{template}.erb")), trim_mode: "-").result_with_hash(locals)
          # A name may stand twice in one signature.
          raise Error, NO_RUBY if template.end_with?(".rb") && Prism.parse(text).failure?

          text
        end

        # @param files [Hash{String => String}] new files, by path
        # @param changed [Hash{String => String}] files that are there
        def write(files, changed = {})
          taken = files.keys.select { |path| File.exist?(File.join(@dir, path)) }
          raise Error, "nothing written, already there: #{taken.join(', ')}" unless taken.empty?

          begun = []
          { "create" => files, "change" => changed }.each do |action, contents|
            contents.each do |path, content|
              @out.puts "#{@pretend ? "would #{action}" : action}  #{path}"
              next if @pretend

              begun << File.join(@dir, path) if action == "create"
              FileUtils.mkdir_p(File.dirname(File.join(@dir, path)))
              File.write(File.join(@dir, path), content)
            end
          end
        rescue SystemCallError => e
          FileUtils.rm_f(begun)
          raise Error, "nothing written: #{e.message}"
        end

        # @return [Boolean] whether the word can name a local variable: `nil`, `self` and the keywords mean something else
        def local?(word)
          parsed = Prism.parse(word)
          parsed.success? && parsed.value.statements.body.first.is_a?(Prism::CallNode)
        end

        def snake(name)
          raise Error, "#{name.inspect} is not a name: use letters, digits, _ and -" unless name.match?(/\A[a-zA-Z][\w-]*\z/)

          Casing.convert(name, :snake)
        end

        def pluralize(word) = word.end_with?("s", "x", "z", "ch", "sh") ? "#{word}es" : "#{word.sub(/([^aeiou])y\z/, '\1ie')}s"
      end
    end
  end
end
