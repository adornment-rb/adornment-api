# frozen_string_literal: true

module Adornment
  module API
    class Compiler
      # Compiles an action's `Output`s and declared errors into {API::Outputs} objects.
      module Outputs
        # Output schemas that are markers (by identity) => their kind.
        MARKERS = { ::File => :file, Redirect => :redirect }.compare_by_identity.freeze
        # Class of any other Output schema => its kind; everything else goes through an adapter.
        KINDS = { NilClass => :empty, Model::AnyOf::Type => :any_of, Array => :list, JSONAPI::Document => :json_api }.freeze

        # The kinds whose media type `type:` sets.
        TYPED = %i[file schema list any_of].freeze

        class << self
          # Every `Output` of the action, one per status; the first declares the default status.
          # @param casing [Symbol, nil] `App[casing:]`, the style of bodies without `casing:`
          # @return [API::Outputs::Spec, nil]
          def spec(where, annotations, problems, casing = nil)
            outputs = annotations.grep(Output)
            if outputs.empty?
              problems << "#{where}: missing Output (declare Output Schema, Output [Schema] or Output nil, status: 204)"
              return nil
            end

            outputs.group_by(&:status).each do |status, same|
              problems << "#{where}: #{same.size} Outputs declare status #{status}; declare one per status" if same.size > 1
            end
            bodies = outputs.to_h { |output| [output.status, body(where, output, problems, casing)] }
            headers = outputs.to_h do |output|
              implicit = bodies[output.status].is_a?(API::Outputs::RedirectBody) ? { "Location" => String } : {}
              [output.status, header_spec(where, implicit.merge(declared_headers(where, output.headers, problems)), problems)]
            end
            descriptions = outputs.to_h { |output| [output.status, output.description] }.compact
            descriptions.each_value do |text|
              problems << "#{where}: Output description: must be a String, got #{text.inspect}" unless text.is_a?(String)
            end
            API::Outputs::Spec.new(bodies, headers, outputs.first.status, descriptions)
          end

          def body(where, output, problems, casing = nil)
            status = output.status
            unless status.is_a?(Integer) && (100..599).cover?(status)
              problems << "#{where}: Output status must be an Integer in 100..599, got #{status.inspect}"
              return nil
            end

            schema = output.schema
            kind = MARKERS[schema] || KINDS[schema.class] || :schema
            if API::Outputs.bodiless?(status) && !%i[empty redirect].include?(kind)
              problems << "#{where}: Output status #{status} has no body in HTTP (1xx, 204 and 304 never do): " \
                          "declare `Output nil, status: #{status}`, or another status for #{schema.inspect}"
              return nil
            end
            unless output.casing.nil?
              problem = casing_problem(output, kind)
              problems << "#{where}: Output #{status}: casing: #{problem}" if problem
              casing = Casing.resolve(output.casing, casing) unless problem
            end
            if output.type && !TYPED.include?(kind)
              problems << "#{where}: Output type: applies to Output File and to JSON bodies, got it for #{schema.inspect}"
            elsif output.type && kind != :file && !(output.type.is_a?(String) && Runtime::Sources::JSON_MEDIA.match?(output.type))
              problems << "#{where}: Output type: of a JSON body must be a JSON media type, got #{output.type.inspect}"
            end
            return json_api(where, status, output, problems, casing) if kind == :json_api
            return any_of(where, status, output, problems, casing) if kind == :any_of

            problems << "#{where}: Output selection: applies to Output JSONAPI[...]" if output.selection
            case kind
            when :empty then API::Outputs::Empty::INSTANCE
            when :file then file(where, output, problems)
            when :redirect
              problems << "#{where}: Output Redirect needs a 3xx status, got #{status}" unless (300..399).cover?(status)
              API::Outputs::RedirectBody::INSTANCE
            when :list
              unless schema.size == 1
                problems << "#{where}: Output [Schema] takes exactly one schema"
                return nil
              end
              (found = adapter(where, status, schema.first, problems, casing)) && API::Outputs::ListBody.new(found, *output.type)
            else
              (found = adapter(where, status, schema, problems, casing)) && API::Outputs::SchemaBody.new(found, *output.type)
            end
          end

          # `AnyOf[A, B]`: one of several schemas, or of several documents (`AnyOf[JSONAPI[A], JSONAPI[B]]`).
          def any_of(where, status, output, problems, casing)
            members = output.schema.members
            problems << "#{where}: AnyOf takes at least two schemas" if members.size < 2
            unless output.schema.options.empty?
              problems << "#{where}: AnyOf takes schemas only, got #{output.schema.options.keys.map { |key| "#{key}:" }.join(', ')}"
            end
            return any_of_documents(where, status, output, problems, casing) if members.any?(JSONAPI::Document)

            problems << "#{where}: Output selection: applies to Output JSONAPI[...]" if output.selection
            adapters = members.map { |member| adapter(where, status, member, problems, casing) }
            adapters.all? ? API::Outputs::AnyOfBody.new(adapters.freeze, *output.type) : nil
          end

          def any_of_documents(where, status, output, problems, casing)
            problems << "#{where}: Output selection: applies to one JSONAPI[...], not to an AnyOf" if output.selection
            problems << "#{where}: Output type: does not apply to JSONAPI[...]" if output.type
            unless output.schema.members.all?(JSONAPI::Document)
              problems << "#{where}: AnyOf takes JSONAPI[...] documents or other schemas, not both"
              return nil
            end

            bodies = output.schema.members.map { |document| json_api(where, status, Output.new(document, status: status), problems, casing) }
            bodies.all? ? API::Outputs::AnyOfDocumentsBody.new(bodies.freeze) : nil
          end

          # `JSONAPI[Resource]` or `JSONAPI[[Resource]]`: a resource model, or a list of one, its
          # member names in `casing`.
          def json_api(where, status, output, problems, casing)
            wrapped = output.schema.schema
            collection = wrapped.is_a?(Array)
            schema = collection && wrapped.size == 1 ? wrapped.first : wrapped
            unless JSONAPI.resource(schema)
              problems << "#{where}: Output JSONAPI[...] takes a resource model class (include Adornment::API::JSONAPI::Resource[type: ...]) " \
                          "or [Resource], got #{output.schema.inspect}"
              return nil
            end
            problems << "#{where}: Output selection: must be true or false" unless [true, false].include?(output.selection)

            JSONAPI.definition(schema, casing)
            meta = output.schema.meta && ModelAdapter.new(output.schema.meta, :output, casing: casing)
            API::Outputs::JSONAPIBody.new(adapter(where, status, schema, problems, casing), collection: collection,
                                                                                            selection: output.selection == true, meta: meta)
          rescue Model::DefinitionError => e
            problems << "#{where}: #{e.message}"
            nil
          end

          def file(where, output, problems)
            type = output.type || "application/octet-stream"
            problems << "#{where}: Output File type: must be a media type String, got #{type.inspect}" unless type.is_a?(String) && type.include?("/")
            API::Outputs::FileBody.new(type)
          end

          # Kinds whose bodies have no model fields to name.
          UNNAMED = %i[empty file redirect].freeze

          # @return [String, nil] what is wrong with an Output's own `casing:`
          def casing_problem(output, kind)
            problem = Casing.problem(output.casing)
            return problem if problem
            return "applies to JSON bodies of models, not to #{output.schema.inspect}" if UNNAMED.include?(kind)
            return nil if kind == :json_api

            schemas = case kind
                      when :any_of then output.schema.members
                      when :list then output.schema
                      else [output.schema]
                      end
            other = schemas.find { |schema| !ModelAdapter.handles?(schema) && !schema.is_a?(JSONAPI::Document) }
            "applies to Model classes, not to #{other.inspect}" if other
          end

          # @param casing [Symbol, nil] the style of the body (a model adapter's casing)
          def adapter(where, status, schema, problems, casing = nil)
            if schema.is_a?(JSONAPI::Document)
              problems << "#{where}: Output #{status}: #{schema.inspect} is a whole document and cannot be nested " \
                          "(write JSONAPI[[Resource]] for a collection)"
              return nil
            end

            found = Schema.build(schema)
            problems << "#{where}: Output #{status}: #{schema.inspect} has no registered schema adapter" unless found
            found = found.for_output if found.respond_to?(:for_output)
            found.respond_to?(:with_casing) ? found.with_casing(casing) : found
          end

          # A header name as HTTP writes one (RFC 9110 `token`).
          HEADER_NAME = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/

          # @return [Hash] `headers`, or none when it is not a Hash of names (a problem)
          def declared_headers(where, headers, problems)
            return headers if headers.is_a?(Hash)

            problems << "#{where}: Output headers: must be a Hash of name => type (\"X-Total\" => Integer), got #{headers.inspect}"
            {}
          end

          def header_spec(where, headers, problems)
            headers.each do |header, type|
              unless (header.is_a?(String) || header.is_a?(Symbol)) && HEADER_NAME.match?(header)
                next problems << "#{where}: header name #{header.inspect} must be a String of the characters HTTP allows in a header name"
              end
              next if API::Outputs::HEADER_TYPES.key?(type)

              problems << "#{where}: header #{header} type must be one of #{API::Outputs::HEADER_TYPES.keys.join(', ')}, got #{type.inspect}"
            end
            API::Outputs::HeaderSpec.new(headers)
          end

          # @param declared [Array<Array(Object, String)>] [error, where it was declared]
          # @param registry [Runtime::ErrorRegistry] how exceptions that are not HTTPErrors are answered
          # @return [Hash{Class => API::Outputs::ErrorSpec}] the first declaration of each error wins;
          #   an exception class contributes every error its registry entry may return
          def errors(declared, registry, problems)
            found = declared.flat_map { |error, where| declared_errors(where, error, registry, problems).map { |klass| [klass, where] } }
            found.uniq(&:first).to_h do |error, where|
              header_spec("#{where}: #{error}", error.headers, problems)
              [error, API::Outputs::ErrorSpec.new(error)]
            end
          end

          def declared_errors(where, error, registry, problems)
            if error.is_a?(Class) && error < HTTPError && error.status
              wrong = ErrorSettings.problems(error)
              return [error] if wrong.empty?

              problems.concat(wrong.map { |problem| "#{where}: #{problem}" })
              return []
            end

            entry = registry.declared(error) if error.is_a?(Module) && !(error.is_a?(Class) && error <= HTTPError)
            return entry.errors.flat_map { |found| declared_errors(where, found, registry, problems) } if entry

            problems << "#{where}: Raises #{error.inspect} must be an Adornment::API::HTTPError subclass with a status, " \
                        "or an exception class mapped with `from` or `ExceptionHandler`"
            []
          end
        end
      end
    end
  end
end
