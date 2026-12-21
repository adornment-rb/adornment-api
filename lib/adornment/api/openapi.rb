# frozen_string_literal: true

module Adornment
  module API
    # OpenAPI 3.1 generation from the built registry. The output is deterministic: paths,
    # responses and components are sorted, so documents can be snapshot-tested and diffed.
    module OpenAPI
      VERSION = "3.1.0"

      # OpenAPI's own order of operations inside a path item.
      VERB_ORDER = %w[GET PUT POST DELETE OPTIONS HEAD PATCH].freeze

      ERROR_OUT = {
        "type" => "object",
        "properties" => { "code" => { "type" => "string" }, "message" => { "type" => "string" } },
        "required" => %w[code message]
      }.freeze

      # The validation error schemas of the default error formatter, referenced by every 422 response.
      VALIDATION_ERROR = {
        "type" => "object",
        "title" => "ValidationError",
        "properties" => {
          "loc" => { "type" => "array", "title" => "Location", "items" => { "anyOf" => [{ "type" => "string" }, { "type" => "integer" }] } },
          "msg" => { "type" => "string", "title" => "Message" },
          "type" => { "type" => "string", "title" => "Error Type" },
          "ctx" => { "type" => "object", "title" => "Context" }
        },
        "required" => %w[loc msg type]
      }.freeze

      HTTP_VALIDATION_ERROR = {
        "type" => "object",
        "title" => "HTTPValidationError",
        "properties" => {
          "detail" => { "type" => "array", "title" => "Detail", "items" => { "$ref" => "#/components/schemas/ValidationError" } }
        }
      }.freeze

      # Schema for a scheme's HTTP 401 body: `{"detail": "Not authenticated"}`.
      NOT_AUTHENTICATED = {
        "type" => "object",
        "title" => "NotAuthenticated",
        "properties" => { "detail" => { "type" => "string", "title" => "Detail" } },
        "required" => %w[detail]
      }.freeze

      # Whether a form is multipart => its media type.
      FORM_TYPES = { false => "application/x-www-form-urlencoded", true => "multipart/form-data" }.freeze

      # Parameter kind => OpenAPI `in`.
      PARAMETER_IN = { path: "path", query: "query", header: "header", cookie: "cookie" }.freeze
      # Parameter kind => its position in path, query, header, cookie order.
      PARAMETER_ORDER = PARAMETER_IN.keys.each_with_index.to_h.freeze

      # Names components: after the schema's own name (a contract or Model class), then a constant
      # that holds it, then a name derived from where it is used. Identical schemas share one
      # component. Lives only while one document is generated, and so does its constant index.
      #
      # Model classes go through adornment-model's schema generator
      # ({Adornment::Model::JSONSchema::Generator}), which places nested models in components too
      # (`$ref`s, so recursion terminates). A model used both as input and as output whose two
      # schemas differ gets two components, `<Name>Input` and `<Name>Output`; JSON:API resources
      # and documents are `<Name>Resource`, `<Name>Document`, `<Name>CollectionDocument`.
      #
      # A casing ({Casing}) has a generator of its own, which renames properties and documents
      # map keys. A model written in more than one style gets one component per style; those not in
      # the app's style are suffixed with the style (`AddressCamel`, `AddressDeclared`).
      # @api private
      class Components
        PREFIX = "#/components/schemas/"
        # The names {#add} gives the framework's own schemas: a model or other component never
        # takes one, whichever is registered first (it gets a `_N` suffix instead).
        RESERVED = /\A(?:ValidationError|HTTPValidationError|NotAuthenticated|ErrorOut|Body_.+|Error_.+)\z/

        NO_STYLES = [].freeze

        def self.ref(name) = { "$ref" => "#{PREFIX}#{name}" }

        # @param split [Hash{Class => true}] model classes whose input and output schemas differ
        # @param styles [Hash{Class => Array<Symbol, nil>}] the casings each model class is
        #   written in (nil: the declared names)
        # @param default [Symbol, nil] `App[casing:]`
        def initialize(split = {}.compare_by_identity, styles = {}.compare_by_identity, default = nil)
          @schemas = {}
          @names = {}.compare_by_identity
          @constants = {}.compare_by_identity
          @split = split
          @model_names = {}
          @json_api = {}
          @near = nil
          @fallback = nil
          @styles = styles
          @default = default
          @generators = { nil => Model::JSONSchema::Generator.new(prefix: PREFIX, namer: method(:model_name)) }
        end

        # @return [Hash{String => Hash}] every component, model definitions included
        def schemas
          until (pending = @json_api.reject { |_, name| @schemas.key?(name) }).empty?
            pending.each { |(model, kind, casing, meta), name| @schemas[name] = JSONAPI::Schema.build(self, model, kind, casing, meta) }
          end
          @generators.each_value.reduce(@schemas) { |all, generator| all.merge(generator.definitions) }
        end

        # @param style [Symbol, nil] the casing of the value
        # @return [Adornment::Model::JSONSchema::Generator] for parameter types holding models
        #   (`Body[List[ItemIn]]`)
        def model_generator(style = nil)
          @generators[style] ||= Model::JSONSchema::Generator.new(
            prefix: PREFIX, namer: -> (model, direction) { model_name(model, direction, style) }, casing: style || :declared
          )
        end

        # @return [Hash] a `$ref` to the adapter's component
        def ref(adapter, near:, fallback:)
          return model_ref(adapter.model, adapter.direction, near: near, fallback: fallback, casing: adapter.casing) if adapter.is_a?(ModelAdapter)
          if adapter.is_a?(JSONAPI::RequestAdapter)
            return json_api_ref(adapter.model, adapter.lenient ? :lenient_request : :request, near: near, casing: adapter.casing)
          end

          self.class.ref(@names[adapter.identity] ||= register(adapter, near, fallback))
        end

        # @return [Hash] a `$ref` to a model class's component in `direction`
        def model_ref(model, direction, near: nil, fallback: nil, casing: nil)
          @near = near
          @fallback = fallback
          model_generator(casing).ref(model, direction)
        ensure
          @near = @fallback = nil
        end

        # @param kind [Symbol] a key of {JSONAPI::Schema::SUFFIXES}
        # @param casing [Symbol, nil] the document's casing; its name is suffixed as a model's is
        # @return [Hash] a `$ref` to a JSON:API component of a resource model (built by {#schemas})
        # @param meta [Class, nil] a document's declared meta (documents of one resource with
        #   different meta are different components)
        def json_api_ref(model, kind, near: nil, casing: nil, meta: nil)
          name = @json_api[[model, kind, casing, meta]] ||= begin
            base = base_name(model, near, nil)
            base = "#{base}#{(casing || :declared).capitalize}" if casing != @default && @styles.fetch(model, NO_STYLES).size > 1
            unique(JSONAPI::Schema.name(base, kind)).tap { |n| @model_names[n] = true }
          end
          self.class.ref(name)
        end

        # Adds a schema under a fixed name, such as `Body_<operationId>` or a validation error name.
        # @return [Hash] a `$ref` to it
        def add(name, schema)
          @schemas[name] = schema
          self.class.ref(name)
        end

        private

        def register(adapter, near, fallback)
          base = adapter.default_name || constant_name(adapter.identity, near) || fallback
          name = unique(base)
          @schemas[name] = adapter.json_schema(base)
          name
        end

        def unique(base)
          name = base
          name = "#{base}_#{@schemas.size + @model_names.size}" while taken?(name) || (name.equal?(base) && RESERVED.match?(name))
          name
        end

        def taken?(name) = @schemas.key?(name) || @model_names.key?(name)

        def base_name(model, near, fallback) = model.name&.gsub("::", ".") || (near && constant_name(model, near)) || fallback || "AnonymousModel"

        # Called by a model generator once per (class, direction).
        # @param style [Symbol, nil] the generator's casing
        def model_name(model, direction, style = nil)
          base = base_name(model, @near, @fallback)
          base = "#{base}#{direction == :input ? 'Input' : 'Output'}" if @split.key?(model)
          base = "#{base}#{(style || :declared).capitalize}" if style != @default && @styles.fetch(model, NO_STYLES).size > 1
          name = unique(base)
          @model_names[name] = true
          name
        end

        def constant_name(object, near)
          namespaces(near).each do |namespace|
            found = constants_of(namespace)[object]
            return found if found
          end
          nil
        end

        def namespaces(near)
          parts = near.name.to_s.split("::")
          nested = parts.size.downto(1).filter_map { |n| Object.const_get(parts.first(n).join("::")) rescue nil } # rubocop:disable Style/RescueModifier
          (nested + [Object]).select { |m| m.is_a?(Module) }.uniq
        end

        # value => "Namespace.CONST" for every loaded constant of `namespace` (autoloads skipped).
        def constants_of(namespace)
          @constants[namespace] ||= begin
            verbose = $VERBOSE
            $VERBOSE = nil
            namespace.constants(false).each_with_object({}.compare_by_identity) do |const, table|
              next if namespace.autoload?(const)

              value = namespace.const_get(const, false)
              prefix = namespace.equal?(Object) ? "" : "#{namespace.name.gsub('::', '.')}."
              table[value] ||= "#{prefix}#{const}"
            rescue StandardError, LoadError
              next
            end
          ensure
            $VERBOSE = verbose
          end
        end
      end

      # Builds the document.
      class Generator
        # Output body class => the method that describes its content (nil: no body).
        CONTENT = {
          Outputs::SchemaBody => :schema_content, Outputs::ListBody => :list_content, Outputs::OneOfBody => :one_of_content,
          Outputs::FileBody => :file_content, Outputs::Empty => nil, Outputs::RedirectBody => nil,
          Outputs::JSONAPIBody => :json_api_content, Outputs::OneOfDocumentsBody => :one_of_documents_content
        }.freeze

        # @param handlers [Array<Runtime::Handler>]
        # @param info [Hash] `title:`, `version:`, `description:`
        # @param servers [Array<Hash>, nil] `{ url:, description: }`
        # @param tag_docs [Hash{String => String}] tag name => description, in this order
        # @param renderer [#openapi_ref] the app's error renderer, which documents error responses
        # @param casing [Symbol, nil] `App[casing:]`
        def initialize(handlers, info:, servers: nil, tag_docs: {}, renderer: Runtime::Renderers::Default::INSTANCE, casing: nil)
          @handlers = handlers.reject { |handler| handler.metadata.hidden }
          @renderer = renderer
          @info = info
          @servers = servers
          @tag_docs = tag_docs
          @components = Components.new(Generator.split(@handlers), Generator.styles(@handlers), casing)
          @schemes = {}
        end

        # The model classes of `handlers` (nested ones included) used both as input and as output
        # with different schemas.
        # @return [Hash{Class => true}]
        def self.split(handlers)
          used = { input: {}.compare_by_identity, output: {}.compare_by_identity }
          handlers.each do |handler|
            handler.plan.params.each do |param|
              collect(param.adapter.model, :input, used) if param.adapter.is_a?(ModelAdapter)
              collect_request(param.adapter.model, used) if param.adapter.is_a?(JSONAPI::RequestAdapter)
              collect_node(param.caster.adapter.node, :input, used) if param.caster.is_a?(Caster)
            end
            adapters = handler.output.responses.values.flat_map { |body| body.respond_to?(:adapters) ? body.adapters : [body.adapter] }
            adapters.each { |adapter| collect(adapter.model, :output, used) if adapter.is_a?(ModelAdapter) }
          end
          probe = Model::JSONSchema::Generator.new(prefix: "#/")
          used[:input].each_key.select { |model| used[:output].key?(model) && probe.object(model, :input) != probe.object(model, :output) }
                      .to_h { |model| [model, true] }.compare_by_identity
        end

        # The casings each model class (nested ones included) is written in, in request
        # bodies and responses.
        # @return [Hash{Class => Array<Symbol, nil>}]
        def self.styles(handlers)
          found = {}.compare_by_identity
          handlers.each do |handler|
            handler.plan.params.each do |param|
              if param.adapter.is_a?(ModelAdapter) || param.adapter.is_a?(JSONAPI::RequestAdapter)
                style_node({ kind: :dto, class: param.adapter.model }, param.adapter.casing, found)
              elsif param.caster.is_a?(Caster)
                style_node(param.caster.adapter.node, param.caster.casing, found)
              end
            end
            adapters = handler.output.responses.values.flat_map { |body| body.respond_to?(:adapters) ? body.adapters : [body.adapter] }
            adapters.each { |a| style_node({ kind: :dto, class: a.model }, a.casing, found) if a.is_a?(ModelAdapter) }
            documents = handler.output.responses.values.flat_map { |body| body.respond_to?(:bodies) ? body.bodies : [body] }
            documents.select { |body| body.respond_to?(:meta) && body.meta }
                     .each { |body| style_node({ kind: :dto, class: body.meta.model }, body.meta.casing, found) }
          end
          found
        end

        def self.style_node(node, style, found)
          case node[:kind]
          when :dto
            styles = found[node[:class]] ||= []
            return if styles.include?(style)

            styles << style
            node[:class].schema[:fields].each { |field| style_node(field[:type], style, found) }
            meta = JSONAPI.resource(node[:class])&.meta # a resource's declared meta
            style_node({ kind: :dto, class: meta }, style, found) if meta
          when :list then style_node(node[:item], style, found)
          when :map then style_node(node[:value], style, found)
          when :any_of then node[:members].each { |member| style_node(member.node, style, found) }
          end
        end

        def self.collect(model, direction, used)
          return if used[direction].key?(model)

          used[direction][model] = true
          model.schema[:fields].each { |field| collect_node(field[:type], direction, used) }
        end

        # The models inside the attributes of a JSON:API request document (the resources themselves have
        # components of their own).
        def self.collect_request(model, used, seen = {}.compare_by_identity)
          return if seen.key?(model)

          seen[model] = true
          definition = JSONAPI.definition(model)
          definition.attributes.each { |field| collect_node(field[:type], :input, used) }
          definition.relationships.each { |relationship| collect_request(relationship.target, used, seen) }
        end

        # The model classes of a type node, at any level.
        def self.collect_node(node, direction, used)
          case node[:kind]
          when :dto then collect(node[:class], direction, used)
          when :list then collect_node(node[:item], direction, used)
          when :map then collect_node(node[:value], direction, used)
          when :any_of then node[:members].each { |member| collect_node(member.node, direction, used) }
          end
        end

        # @return [Hash] frozen, string keys
        def document
          paths = @handlers.group_by { |handler| handler.template.openapi }.sort.to_h do |path, handlers|
            [path, handlers.sort_by { |handler| VERB_ORDER.index(handler.verb) }.to_h { |handler| [handler.verb.downcase, operation(handler)] }]
          end
          components = { "schemas" => @components.schemas.sort.to_h }
          components["securitySchemes"] = @schemes.sort.to_h unless @schemes.empty?
          doc = { "openapi" => VERSION, "info" => @info.compact.transform_keys(&:to_s) }
          doc["servers"] = @servers.map { |server| server.transform_keys(&:to_s) } if @servers
          doc["paths"] = paths
          doc["components"] = components
          doc["tags"] = @tag_docs.map { |name, description| { "name" => name, "description" => description } } unless @tag_docs.empty?
          JSON.parse(JSON.generate(doc), freeze: true)
        end

        private

        def operation(handler)
          metadata = handler.metadata
          out = {
            "operationId" => handler.operation_id,
            "summary" => metadata.summary,
            "description" => metadata.description,
            "tags" => handler.tags.empty? ? [default_tag(handler)] : handler.tags,
            "deprecated" => metadata.deprecated || nil
          }.compact
          security = security(handler)
          out["security"] = security unless security.empty?
          params = parameters(handler)
          out["parameters"] = params unless params.empty?
          body = request_body(handler)
          out["requestBody"] = body if body
          out["responses"] = responses(handler, !security.empty?)
          out.merge!(metadata.extra.transform_keys(&:to_s)) # Merge additional operation metadata.
        end

        # OpenAPI operation `security`: one requirement per scheme name, with the union of the
        # scopes required on every path to it. Adds the schemes to `components.securitySchemes`.
        def security(handler)
          scopes = {}
          Security.requirements(handler.plan.roots).each do |scheme, required|
            @schemes[scheme.scheme_name] = scheme.openapi
            list = (scopes[scheme.scheme_name] ||= [])
            required.each { |scope| list << scope unless list.include?(scope) }
          end
          scopes.map { |name, list| { name => list } }
        end

        def default_tag(handler) = (handler.endpoint.name || "default").split("::").last.delete_suffix("Endpoint")

        def shown(handler) = handler.plan.params.reject { |param| param.options[:include_in_schema] == false }

        # `parameters`: path, query, header and cookie parameters of the action and its
        # dependencies, grouped in that order (`Params` order within a group),
        # each name once; a model's fields become one parameter each.
        def parameters(handler)
          params = shown(handler).select { |param| PARAMETER_IN.key?(param.kind) }
          listed = params.sort_by.with_index { |param, i| [PARAMETER_ORDER.fetch(param.kind), i] }.flat_map do |param|
            next expand(param) if param.fields

            parameter = { "name" => param.key, "in" => PARAMETER_IN.fetch(param.kind), "required" => param.required,
                          "schema" => decorate(param.json_schema(@components.model_generator), param).except("deprecated") }
            parameter["description"] = param.options[:description] if param.options.key?(:description)
            parameter["deprecated"] = true if param.options[:deprecated]
            [parameter]
          end
          listed.concat(selection_parameters(handler)).uniq { |parameter| parameter.values_at("in", "name") }
        end

        # JSON:API `include` and `fields[TYPE]`, read when an Output declares `selection: true`.
        # `fields` has one property per resource type the document may hold (no other is
        # accepted), so Swagger UI's example names real types, not `additionalProp1`.
        def selection_parameters(handler)
          body = handler.output.responses.each_value.find { |each| each.is_a?(Outputs::JSONAPIBody) && each.selection }
          return [] unless body

          members = JSONAPI.reachable_members(body.model, body.casing)
          relationships = JSONAPI.definition(body.model, body.casing).relationships.map(&:key)
          types = members.keys.map { |type| "`#{type}`" }.join(", ")
          include = { "type" => "string", "title" => "Include" }
          include["examples"] = [relationships.first(2).join(",")] unless relationships.empty?
          fields = members.to_h do |type, names|
            [type, { "type" => "string", "description" => "Members of #{type}: #{names.join(', ')}.", "examples" => [names.first(2).join(",")] }]
          end
          [{ "name" => "include", "in" => "query", "required" => false,
             "description" => "JSON:API include paths: comma-separated relationship paths, nested with dots " \
                              "(#{relationships.empty? ? 'none' : relationships.map { |key| "`#{key}`" }.join(', ')} here).",
             "schema" => include },
           { "name" => "fields", "in" => "query", "required" => false, "style" => "deepObject", "explode" => true,
             "description" => "JSON:API sparse fieldsets: `fields[TYPE]=name,other`, for the types #{types}.",
             # Swagger UI fills an object parameter with a sample of its schema, and sends it: every type
             # would be narrowed by default. An empty example leaves it empty.
             "example" => {},
             "schema" => { "type" => "object", "title" => "Fields", "properties" => fields, "additionalProperties" => false } }]
        end

        def selects?(handler) = handler.output.responses.each_value.any? { |body| body.is_a?(Outputs::JSONAPIBody) && body.selection }

        def expand(param)
          adapter = param.adapter
          schema = adapter.is_a?(ModelAdapter) ? @components.model_generator(adapter.casing).object(adapter.model, :input) : param.json_schema
          required = schema.fetch("required", [])
          properties = schema.fetch("properties", {})
          param.fields.map do |field|
            object = field.nested ? { "style" => "deepObject", "explode" => true } : {}
            { "name" => field.wire, "in" => PARAMETER_IN.fetch(param.kind), "required" => required.include?(field.name),
              **object, "schema" => properties.fetch(field.name) }
          end
        end

        # A parameter's schema (its Field's, constraints included, see {Adornment::Model::JSONSchema})
        # with its documentation and default: titled after the wire name (or `title:`).
        # The default is the annotation's `default:` only (never the method's Ruby default), when it
        # serializes to JSON and fits the type (`default: nil` of a non-nilable type is left out).
        # A `$ref` (a model) takes the same keywords beside it (valid in OpenAPI 3.1), on a copy so
        # the shared component is untouched, and keeps the model's own title unless `title:` is given.
        def decorate(schema, param)
          options = param.options
          out = schema.dup
          out["title"] = options.fetch(:title) { API.field_title(param.key || param.name) } if options.key?(:title) || !out.key?("$ref")
          %i[description examples].each { |key| out[key.to_s] = options[key] if options.key?(key) }
          out.merge!(options[:json_schema_extra].transform_keys(&:to_s)) if options[:json_schema_extra]
          out["default"] = plain(param.default) if documented_default?(param)
          out["deprecated"] = true if options[:deprecated]
          out
        end

        def documented_default?(param)
          return false if param.required
          return false if param.default.nil? && !param.nilable

          json_value?(plain(param.default))
        end

        # A default as JSON data: model instances (a `Body[ItemIn]` default is an ItemIn) as their
        # Hashes, in lists too; anything else as it is.
        def plain(value)
          return value.to_wire if Model.model?(value.class)
          if value.is_a?(Array) && value.any? { |item| Model.model?(item.class) }
            return value.map { |item| Model.model?(item.class) ? item.to_wire : item }
          end

          value
        end

        # Whether `value` serializes to JSON. A container that contains itself (directly or through
        # others) has no JSON form; one reached twice without a cycle is serialized by value, so it
        # is fine. `path` holds the containers being walked (by identity), `valid` those already
        # found serializable.
        def json_value?(value, path = nil, valid = nil)
          case value
          when nil, true, false, String, Integer, Symbol then true
          when Float then value.finite?
          when Array, Hash
            path ||= {}.compare_by_identity
            valid ||= {}.compare_by_identity
            return true if valid.key?(value)
            return false if path.key?(value)

            path[value] = true
            ok = if value.is_a?(Array)
                   value.all? { |item| json_value?(item, path, valid) }
                 else
                   value.all? { |key, item| (key.is_a?(String) || key.is_a?(Symbol)) && json_value?(item, path, valid) }
                 end
            path.delete(value)
            valid[value] = true if ok
            ok
          else false
          end
        end

        # Request body schema: one unembedded Body parameter is the whole body; embedded parameters,
        # form fields and files are the properties of a `Body_<operationId>` object.
        def request_body(handler)
          body = shown(handler).select { |param| %i[body form upload].include?(param.kind) }
          return nil if body.empty?

          first = body.first
          if first.kind == :body && !first.embedded
            schema = decorate(input_schema(handler, first), first)
            return { "required" => first.required, "content" => { body_type(first) => { "schema" => schema } } }
          end

          type = first.kind == :body ? JSON_TYPE : FORM_TYPES.fetch(handler.plan.multipart)
          properties = {}
          required = []
          body.each do |param|
            if param.fields
              schema = param.json_schema
              param.fields.each { |field| properties[field.wire] = schema.fetch("properties").fetch(field.name) }
              required.concat(schema.fetch("required", []).map { |name| param.fields.find { |f| f.name == name }.wire })
            else
              properties[param.key] = decorate(input_schema(handler, param), param)
              required << param.key if param.required
            end
          end
          schema = { "type" => "object", "title" => "Body_#{handler.operation_id}", "properties" => properties }
          schema["required"] = required.uniq unless required.empty?
          ref = @components.add("Body_#{handler.operation_id}", schema)
          { "required" => !required.empty?, "content" => { type => { "schema" => ref } } }
        end

        def body_type(param) = param.adapter.is_a?(JSONAPI::RequestAdapter) ? JSONAPI::MEDIA_TYPE : JSON_TYPE

        # A component reference for models, the inline JSON Schema for scalars, lists and files.
        def input_schema(handler, param)
          return param.json_schema(@components.model_generator(param.caster.is_a?(Caster) ? param.caster.casing : nil)) unless param.adapter

          ref = @components.ref(param.adapter, near: handler.endpoint, fallback: camel("#{handler.operation_id}_#{param.name}"))
          param.nilable ? { "anyOf" => [ref, { "type" => "null" }] } : ref
        end

        def responses(handler, secured)
          out = handler.output.responses.to_h { |status, body| [status, success(handler, status, body)] }
          error_classes(handler, secured).each do |status, entries|
            refs = entries.map { |klass, _| @renderer.openapi_ref(klass, @components) }.uniq
            validation = entries.any? { |klass, _| klass <= RequestValidationError }
            response = { "description" => validation ? "Validation Error" : reason(status),
                         "content" => { @renderer.content_type => { "schema" => @renderer.openapi_body(refs) } } }
            headers = error_headers(entries)
            response["headers"] = headers unless headers.empty?
            out[status] = response
          end
          out.sort.to_h { |status, response| [status.to_s, response] }
        end

        def success(handler, status, body)
          response = { "description" => reason(status) }
          describe = CONTENT.fetch(body.class)
          response["content"] = send(describe, handler, status, body) if describe
          headers = handler.output.header_specs.fetch(status).headers.values.to_h do |name, type|
            [name, { "required" => true, "schema" => Outputs::HEADER_TYPES.fetch(type) }]
          end
          response["headers"] = headers.sort.to_h unless headers.empty?
          response
        end

        def schema_ref(handler, status, adapter, suffix = "")
          @components.ref(adapter, near: handler.endpoint, fallback: camel("#{handler.operation_id}_#{status}#{suffix}"))
        end

        def schema_content(handler, status, body) = { body.type => { "schema" => schema_ref(handler, status, body.adapter) } }

        def list_content(handler, status, body)
          { body.type => { "schema" => { "type" => "array", "items" => schema_ref(handler, status, body.adapter) } } }
        end

        def one_of_content(handler, status, body)
          refs = body.adapters.each_with_index.map { |adapter, i| schema_ref(handler, status, adapter, "_#{i + 1}") }
          { body.type => { "schema" => { "oneOf" => refs } } }
        end

        # A JSON:API document: `<Name>Document` or `<Name>CollectionDocument`, with its resources.
        def json_api_content(handler, _status, body)
          kind = body.collection ? :collection : :document
          ref = @components.json_api_ref(body.model, kind, near: handler.endpoint, casing: body.casing, meta: body.meta&.model)
          { JSONAPI::MEDIA_TYPE => { "schema" => ref } }
        end

        def one_of_documents_content(handler, status, body)
          documents = body.bodies.map { |each| json_api_content(handler, status, each)[JSONAPI::MEDIA_TYPE]["schema"] }
          { JSONAPI::MEDIA_TYPE => { "schema" => { "oneOf" => documents } } }
        end

        def file_content(_handler, _status, body) = { body.type => { "schema" => { "type" => "string", "format" => "binary" } } }

        # @return [Hash{Integer => Array(Class, Hash)}] status => [[error class, declared headers], ...]
        def error_classes(handler, secured)
          entries = Hash.new { |h, k| h[k] = [] }
          # implicitly declared, like 422
          entries[401] << [Security::NotAuthenticated, { "www-authenticate" => ["WWW-Authenticate", String] }] if secured
          handler.errors.each_value { |spec| entries[spec.status] << [spec.klass, spec.header_spec.headers] }
          entries[400] << [BadRequest, {}] if selects?(handler) # an include or fields that do not fit
          # a selection reads the query string, which can fail to parse
          entries[422] << [RequestValidationError, {}] unless handler.plan.params.empty? && !selects?(handler)
          entries[500] << [InternalError, {}]
          entries
        end

        def error_headers(entries)
          all = entries.flat_map { |_, headers| headers.values }.uniq(&:first)
          all.sort_by(&:first).to_h do |name, type|
            everywhere = entries.all? { |_, headers| headers.key?(name.downcase) }
            [name, { "required" => everywhere, "schema" => Outputs::HEADER_TYPES.fetch(type) }]
          end
        end

        def reason(status) = STATUS_REASONS.fetch(status, "Response")

        def camel(text) = text.split("_").map(&:capitalize).join
      end
    end
  end
end
