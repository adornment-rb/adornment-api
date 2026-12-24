# frozen_string_literal: true

require "securerandom"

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
        },
        "required" => %w[detail]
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
      # OpenAPI: a header parameter named Accept, Content-Type or Authorization "SHALL be ignored"
      # (the media types and the security schemes describe them). The action still reads it.
      IGNORED_HEADERS = %w[accept content-type authorization].freeze

      # The description of the response to refused parameters.
      VALIDATION = "Validation Error"

      # What a component key may not hold (OpenAPI: `^[a-zA-Z0-9._-]+$`).
      INVALID_KEY = /[^a-zA-Z0-9._-]/

      # @return [String] `name` as a component key
      def self.component_key(name) = name.gsub(INVALID_KEY, "_")

      # The schema of a value that fits one of `schemas` or more: the schemas of an `Output AnyOf`,
      # errors that share a status, or an `Output` and an error. Not `oneOf`, which refuses a value
      # that fits two of them (a model with fewer fields takes what one with more writes).
      # @param schemas [Array<Hash>]
      # @return [Hash]
      def self.any_of(schemas)
        all = schemas.flat_map { |schema| schema.keys == ["anyOf"] ? schema["anyOf"] : [schema] }.uniq
        all.one? ? all.first : { "anyOf" => all }
      end

      # Names components: after the schema's own name (a contract or Model class), then a constant
      # that holds it, then a name derived from where it is used. Identical schemas share one
      # component; a second schema with a name that is taken gets `_2`, a third `_3`. Lives only
      # while one document is generated, and so does its constant index.
      #
      # Model classes go through adornment-model's schema generator
      # ({Adornment::Model::JSONSchema::Generator}), which places nested models in components too
      # (`$ref`s, so recursion terminates). A model used both as input and as output whose two
      # schemas differ, in a model inside it at least, gets two components, `<Name>Input` and
      # `<Name>Output`; JSON:API resources and documents are `<Name>Resource`, `<Name>Document`,
      # `<Name>CollectionDocument`.
      #
      # A casing ({Casing}) has a generator of its own, which renames properties and documents
      # map keys. A model written in more than one style gets one component per style; those not in
      # the app's style are suffixed with the style (`AddressCamel`, `AddressDeclared`).
      #
      # So a model's name depends on every use of the model in the document. Until the last one is
      # known, references hold a placeholder, which {#named} replaces. It carries a random token, so
      # no text of the application's (a description, a default) is taken for one.
      # @api private
      class Components
        PREFIX = "#/components/schemas/"
        # The names {#add} gives the framework's own schemas: a model or other component never
        # takes one, whichever is registered first (it gets a `_N` suffix instead).
        RESERVED = /\A(?:ValidationError|HTTPValidationError|NotAuthenticated|ErrorOut|Body_.+|Error_.+)\z/

        # A model's schema that the document refers to. `kind`: `:input`, `:output` or a key of
        # {JSONAPI::Schema::SUFFIXES}; `style`: its casing (nil: the declared names); `meta`: a
        # JSON:API document's declared meta; `base`: its name without suffixes.
        Use = Data.define(:model, :kind, :style, :meta, :base) do
          def json_api? = JSONAPI::Schema::SUFFIXES.key?(kind)
        end

        def self.ref(name) = { "$ref" => "#{PREFIX}#{name}" }

        # @param default [Symbol, nil] `App[casing:]`
        def initialize(default = nil)
          @default = default
          @schemas = {}   # name => schema, but for the models' schemas
          @added = {}     # what {#add} was given => its name
          @contracts = {}.compare_by_identity
          @constants = {}.compare_by_identity
          @token = "~#{SecureRandom.alphanumeric(12)}." # no component key has a `~`
          @uses = {}      # placeholder => Use
          @json_api = {}  # the arguments of {#json_api_ref} => its placeholder
          @generators = Hash.new do |all, style|
            all[style] = Model::JSONSchema::Generator.new(prefix: PREFIX, casing: style || :declared,
                                                          namer: -> (model, direction) { use(model, direction, style) })
          end
          @near = nil
          @fallback = nil
        end

        # Every component, model definitions included. Call it last: it names the models.
        # @return [Hash{String => Hash}]
        def schemas
          json_api = json_api_schemas
          models = @generators.each_value.map(&:definitions).reduce(json_api, :merge)
          @names = names
          @schemas.merge(models.transform_keys(&@names))
        end

        # @param json [String] a document, its {#schemas} included
        # @return [String] the document with the models' names in its references
        def named(json) = json.gsub(/#{Regexp.escape(@token)}\d+/) { |placeholder| @names.fetch(placeholder) }

        # @param style [Symbol, nil] the casing of the value
        # @return [Adornment::Model::JSONSchema::Generator] for parameter types holding models
        #   (`Body[List[ItemIn]]`)
        def model_generator(style = nil) = @generators[style]

        # @return [Hash] a `$ref` to the adapter's component
        def ref(adapter, near:, fallback:)
          return model_ref(adapter.model, adapter.direction, near: near, fallback: fallback, casing: adapter.casing) if adapter.is_a?(ModelAdapter)
          if adapter.is_a?(JSONAPI::RequestAdapter)
            return json_api_ref(adapter.model, adapter.lenient ? :lenient_request : :request, near: near, casing: adapter.casing)
          end

          self.class.ref(@contracts[adapter.identity] ||= register(adapter, near, fallback))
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
          self.class.ref(@json_api[[model, kind, casing, meta]] ||= use(model, kind, casing, meta, near: near))
        end

        # Adds a schema under a name of its own, such as `Body_<operationId>` or a validation
        # error's. Another schema already there keeps it: this one gets a suffix.
        # @return [Hash] a `$ref` to it
        def add(name, schema)
          key = @added[[name, schema]] ||= free(OpenAPI.component_key(name), @schemas)
          @schemas[key] = schema
          self.class.ref(key)
        end

        private

        def register(adapter, near, fallback)
          base = adapter.default_name || constant_name(adapter.identity, near) || fallback
          name = unique(base, @schemas)
          @schemas[name] = adapter.json_schema(base)
          name
        end

        # Called by a model generator once per (class, direction).
        # @return [String] the placeholder of a new {Use}
        def use(model, kind, style, meta = nil, near: @near)
          base = model.name&.gsub("::", ".") || (near && constant_name(model, near)) || @fallback || "AnonymousModel"
          placeholder = "#{@token}#{@uses.size}"
          @uses[placeholder] = Use.new(model: model, kind: kind, style: style, meta: meta, base: base)
          placeholder
        end

        # A JSON:API schema refers to others, so building one may add more to build.
        # @return [Hash{String => Hash}] placeholder => schema
        def json_api_schemas
          built = {}
          until (pending = @json_api.reject { |_, placeholder| built.key?(placeholder) }).empty?
            pending.each { |(model, kind, casing, meta), placeholder| built[placeholder] = JSONAPI::Schema.build(self, model, kind, casing, meta) }
          end
          built
        end

        # @return [Hash{String => String}] placeholder => component name, one for all uses of one schema
        def names
          uses = @uses.each_value.group_by(&:model)
          styled = uses.select { |_, same| same.map(&:style).uniq.size > 1 }
          split = uses.select { |model, same| (%i[input output] - same.map(&:kind)).empty? && differ?(model) }
          taken = @schemas.dup
          names = {}
          @uses.transform_values do |use|
            kind = use.kind if use.json_api? || split.key?(use.model)
            style = (use.style || :declared).capitalize if use.style != @default && styled.key?(use.model)
            names[[use.model, kind, use.style, use.meta]] ||= unique(full_name(use.base, kind, style), taken).tap { |name| taken[name] = true }
          end
        end

        def full_name(base, kind, style)
          case kind
          when nil then "#{base}#{style}"
          when :input, :output then "#{base}#{kind.capitalize}#{style}"
          else JSONAPI::Schema.name("#{base}#{style}", kind)
          end
        end

        # Whether what a model reads and what it writes have different schemas: its own or those of
        # a model inside it.
        def differ?(model)
          input, output = %i[input output].map do |direction|
            generator = Model::JSONSchema::Generator.new(namer: -> (klass, _) { klass.object_id.to_s })
            generator.ref(model, direction)
            generator.definitions
          end
          input != output
        end

        # @param taken [Hash{String => Object}] by component name
        def unique(base, taken)
          name = OpenAPI.component_key(base)
          RESERVED.match?(name) ? numbered(name, taken) : free(name, taken)
        end

        def free(name, taken) = taken.key?(name) ? numbered(name, taken) : name

        def numbered(name, taken)
          number = 2
          number += 1 while taken.key?("#{name}_#{number}")
          "#{name}_#{number}"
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
          Outputs::SchemaBody => :schema_content, Outputs::ListBody => :list_content, Outputs::AnyOfBody => :any_of_content,
          Outputs::FileBody => :file_content, Outputs::Empty => nil, Outputs::RedirectBody => nil,
          Outputs::JSONAPIBody => :json_api_content, Outputs::AnyOfDocumentsBody => :any_of_documents_content
        }.freeze

        # The type node of a default without one of its own: an upload's, or a whole model's.
        ANY = { kind: :any, nullable: true, constraints: {}.freeze }.freeze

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
          @components = Components.new(casing)
          @schemes = {}
        end

        # @return [Hash] frozen, string keys
        def document
          # The framework's errors take their component names first: a declared one may have the same code.
          @handlers.flat_map { |handler| implicit_errors(handler).keys }.uniq.each { |klass| @renderer.openapi_ref(klass, @components) }
          # One path item for `/items/{id}` and `/items/{item_id}`: OpenAPI takes them for one path.
          # The first operation mounted names its parameters.
          same_path = @handlers.group_by { |handler| handler.template.key }.each_value.to_h { |handlers| [handlers.first.template, handlers] }
          paths = same_path.sort_by { |template, _| template.openapi }.to_h do |template, handlers|
            sorted = handlers.sort_by { |handler| VERB_ORDER.index(handler.verb) }
            [template.openapi, sorted.to_h { |handler| [handler.verb.downcase, operation(handler, template)] }]
          end
          components = { "schemas" => @components.schemas.sort.to_h }
          components["securitySchemes"] = @schemes.sort.to_h unless @schemes.empty?
          doc = { "openapi" => VERSION, "info" => @info.compact.transform_keys(&:to_s) }
          doc["servers"] = @servers.map { |server| server.compact.transform_keys(&:to_s) } if @servers
          doc["paths"] = paths
          doc["components"] = components
          doc["tags"] = @tag_docs.map { |name, description| { "name" => name, "description" => description } } unless @tag_docs.empty?
          JSON.parse(@components.named(JSON.generate(doc)), freeze: true)
        end

        private

        # @param template [RouteTemplate::Template] the path item's
        def operation(handler, template)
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
          params = parameters(handler, template)
          out["parameters"] = params unless params.empty?
          body = request_body(handler)
          out["requestBody"] = body if body
          out["responses"] = responses(handler)
          out.merge!(metadata.extra.transform_keys(&:to_s)) # Merge additional operation metadata.
        end

        # OpenAPI operation `security`: the alternatives a request may choose from, each the schemes it
        # must satisfy together. The schemes that answer 401 without credentials are in every one;
        # a scheme with `auto_error: false` adds an alternative. When all are optional, the first
        # alternative asks for nothing (`{}`), unless the operation declares a 401 of its own: then a
        # dependency refuses a request that has none of them. A scheme has the union of the scopes
        # required on every path to it. Adds the schemes to `components.securitySchemes`.
        # @return [Array<Hash{String => Array<String>}>] empty for an operation without schemes
        def security(handler)
          scopes = Hash.new { |all, name| all[name] = [] }
          required = []
          Security.requirements(handler.plan.roots).each do |scheme, needed|
            name = OpenAPI.component_key(scheme.scheme_name)
            @schemes[name] = scheme.openapi
            scopes[name] |= needed
            required |= [name] if scheme.auto_error
          end
          return [] if scopes.empty?

          always = scopes.slice(*required)
          alternatives = scopes.except(*required).map { |name, needed| always.merge(name => needed) }
          refused = always.empty? && handler.errors.each_value.any? { |spec| spec.status == 401 }
          refused ? alternatives : [always, *alternatives]
        end

        def default_tag(handler)
          name = (handler.endpoint.name || "default").split("::").last
          name == "Endpoint" ? name : name.delete_suffix("Endpoint")
        end

        # A path parameter is always shown: the path has its name.
        def shown(handler)
          handler.plan.params.reject do |param|
            (param.options[:include_in_schema] == false && param.kind != :path) ||
              (param.kind == :header && !param.fields && IGNORED_HEADERS.include?(param.key.downcase))
          end
        end

        # `parameters`: path, query, header and cookie parameters of the action and its
        # dependencies, grouped in that order (`Params` order within a group),
        # each name once; a model's fields become one parameter each. Path parameters have the names
        # they have in `template`.
        def parameters(handler, template)
          params = shown(handler).select { |param| PARAMETER_IN.key?(param.kind) }
          listed = params.sort_by.with_index { |param, i| [PARAMETER_ORDER.fetch(param.kind), i] }.flat_map do |param|
            next expand(param) if param.fields

            name = param.kind == :path ? template.param_names.fetch(param.index).name : param.key
            parameter = { "name" => name, "in" => PARAMETER_IN.fetch(param.kind), "required" => param.required,
                          "schema" => decorate(param.json_schema(@components.model_generator), param).except("deprecated") }
            parameter.merge!(said(param))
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
          schema = fields_schema(param)
          required = schema.fetch("required", [])
          properties = schema.fetch("properties", {})
          param.fields.map do |field|
            object = field.nested ? { "style" => "deepObject", "explode" => true } : {}
            schema = properties.fetch(field.name)
            { "name" => field.wire, "in" => PARAMETER_IN.fetch(param.kind), "required" => required.include?(field.name),
              **object, **schema.slice("description", "deprecated"), "schema" => schema.except("deprecated") }
          end
        end

        # The object schema of a model read field by field, the models inside it as components.
        def fields_schema(param)
          adapter = param.adapter
          adapter.is_a?(ModelAdapter) ? @components.model_generator(adapter.casing).object(adapter.model, :input) : param.json_schema
        end

        # A parameter's schema (its Field's, constraints included, see {Adornment::Model::JSONSchema})
        # with its documentation and default: titled after the wire name (or `title:`).
        # The default is the annotation's `default:` only (never the method's Ruby default), when it
        # serializes to JSON and fits the type (`default: nil` of a non-nilable type is left out),
        # written as a request would send it.
        # A `$ref` (a model) takes the same keywords beside it (valid in OpenAPI 3.1), on a copy so
        # the shared component is untouched, and keeps the model's own title unless `title:` is given.
        def decorate(schema, param)
          options = param.options
          out = schema.dup
          out["title"] = options.fetch(:title) { API.field_title(param.key || param.name) } if options.key?(:title) || !out.key?("$ref")
          %i[description examples].each { |key| out[key.to_s] = options[key] if options.key?(key) }
          out.merge!(options[:json_schema_extra].transform_keys(&:to_s)) if options[:json_schema_extra]
          out.merge!(default(param)) unless param.required || (param.default.nil? && !param.nilable)
          out["deprecated"] = true if options[:deprecated]
          out
        end

        # @return [Hash] `{ "default" => ... }`; empty for a value without a JSON form, or with two map
        #   keys that are one in the casing
        def default(param)
          type, casing = if param.caster.is_a?(Caster) then [param.caster.adapter.node, param.caster.casing]
                         else [ANY, param.adapter.is_a?(ModelAdapter) ? param.adapter.casing : nil]
                         end
          @components.model_generator(casing).property({ name: param.name, type: type, default: param.default }, :input).slice("default")
        end

        # Request body schema: one unembedded Body parameter is the whole body; embedded parameters,
        # form fields and files are the properties of a `Body_<operationId>` object.
        def request_body(handler)
          body = shown(handler).select { |param| %i[body form upload].include?(param.kind) }
          return nil if body.empty?

          first = body.first
          if first.kind == :body && !first.embedded
            schema = decorate(input_schema(handler, first), first)
            return { **said(first), "required" => first.required, "content" => { body_type(first) => { "schema" => schema } } }
          end

          type = first.kind == :body ? JSON_TYPE : FORM_TYPES.fetch(handler.plan.multipart)
          properties = {}
          required = []
          body.each do |param|
            if param.fields
              schema = fields_schema(param)
              param.fields.each { |field| properties[field.wire] = schema.fetch("properties").fetch(field.name) }
              required.concat(schema.fetch("required", []).map { |name| param.fields.find { |f| f.name == name }.wire })
            else
              properties[param.key] = decorate(input_schema(handler, param), param)
              required << param.key if param.required
            end
          end
          schema = { "type" => "object", "title" => "Body_#{handler.operation_id}", "properties" => properties }
          whole = first if body.size == 1 && first.fields # the form is this model
          schema.merge!(fields_schema(whole).slice("description")) if whole
          schema["required"] = required.uniq unless required.empty?
          ref = @components.add("Body_#{handler.operation_id}", schema)
          { **(whole ? said(whole) : {}), "required" => !required.empty?, "content" => { type => { "schema" => ref } } }
        end

        # A parameter's `description:`, for the object of the document that stands for it.
        def said(param) = param.options.slice(:description).transform_keys(&:to_s)

        def body_type(param) = param.adapter.is_a?(JSONAPI::RequestAdapter) ? JSONAPI::MEDIA_TYPE : JSON_TYPE

        # A component reference for models, the inline JSON Schema for scalars, lists and files.
        def input_schema(handler, param)
          return param.json_schema(@components.model_generator(param.caster.is_a?(Caster) ? param.caster.casing : nil)) unless param.adapter

          ref = @components.ref(param.adapter, near: handler.endpoint, fallback: camel("#{handler.operation_id}_#{param.name}"))
          param.nilable ? { "anyOf" => [ref, { "type" => "null" }] } : ref
        end

        def responses(handler)
          out = handler.output.responses.to_h { |status, body| [status, success(handler, status, body)] }
          out.merge!(errors(handler)) do |status, declared, error|
            { "description" => both(handler, status, error["description"]), **either(declared, error) }
          end
          out.sort.to_h { |status, response| [status.to_s, response] }
        end

        # What the `Output` and the errors of one status say, where they say more than the status does.
        def both(handler, status, error)
          said = [handler.output.descriptions[status], (error unless [reason(status), VALIDATION].include?(error))].compact
          said.empty? ? reason(status) : said.join("\n\n")
        end

        # @return [Hash{Integer => Hash}] the error responses, by status
        def errors(handler)
          declared = handler.errors.each_value.to_h { |spec| [spec.klass, spec.header_spec.headers] }
          implicit_errors(handler).merge(declared).group_by { |klass, _| klass.status }.to_h do |status, entries|
            response = { "description" => error_text(status, entries.map(&:first)) }
            unless Outputs.bodiless?(status)
              refs = entries.map { |klass, _| @renderer.openapi_ref(klass, @components) }.uniq
              response["content"] = { @renderer.content_type => { "schema" => @renderer.openapi_body(refs) } }
            end
            headers = error_headers(entries)
            response["headers"] = headers unless headers.empty?
            [status, response]
          end
        end

        # The description of the errors one status answers with: the error's own, or each one's by its
        # code when there are several (a Markdown list); without one, what the status is called.
        def error_text(status, classes)
          return classes.any? { |klass| klass <= RequestValidationError } ? VALIDATION : reason(status) if classes.none?(&:description)
          return classes.first.description if classes.size == 1

          classes.map { |klass| "- `#{klass.code}`: #{(klass.description || klass.title).gsub("\n", "\n  ")}" }.join("\n")
        end

        # The response of a status that has both an `Output` and errors: either body, by media type,
        # and only the headers of both are certain to be there.
        def either(declared, error)
          content = declared.fetch("content", {}).merge(error.fetch("content", {})) do |_, one, other|
            { "schema" => OpenAPI.any_of([one["schema"], other["schema"]]) }
          end
          response = content.empty? ? {} : { "content" => content }
          headers = [declared, error].map { |each| each.fetch("headers", {}) }
          names = headers.flat_map(&:keys).uniq.sort
          return response if names.empty?

          response.merge("headers" => names.to_h do |name|
            found = headers.filter_map { |each| each[name] }
            [name, found.first.merge("required" => found.size == 2 && found.all? { |each| each["required"] })]
          end)
        end

        def success(handler, status, body)
          response = { "description" => handler.output.descriptions.fetch(status) { reason(status) } }
          describe = CONTENT.fetch(body.class)
          response["content"] = send(describe, handler, status, body) if describe
          headers = handler.output.header_specs.fetch(status).headers.values.to_h do |name, type|
            [name, { "required" => true, "schema" => Outputs::HEADER_TYPES.fetch(type) }]
          end
          response["headers"] = headers.sort.to_h unless headers.empty?
          response
        end

        def schema_ref(handler, status, adapter, suffix = "")
          @components.ref(adapter, near: handler.endpoint, fallback: "#{camel("#{handler.operation_id}_#{status}")}#{suffix}")
        end

        def schema_content(handler, status, body) = { body.type => { "schema" => schema_ref(handler, status, body.adapter) } }

        def list_content(handler, status, body)
          { body.type => { "schema" => { "type" => "array", "items" => schema_ref(handler, status, body.adapter) } } }
        end

        def any_of_content(handler, status, body)
          refs = body.adapters.each_with_index.map { |adapter, i| schema_ref(handler, status, adapter, "_#{i + 1}") }.uniq
          { body.type => { "schema" => OpenAPI.any_of(refs) } }
        end

        # A JSON:API document: `<Name>Document` or `<Name>CollectionDocument`, with its resources.
        def json_api_content(handler, _status, body)
          kind = body.collection ? :collection : :document
          ref = @components.json_api_ref(body.model, kind, near: handler.endpoint, casing: body.casing, meta: body.meta&.model)
          { JSONAPI::MEDIA_TYPE => { "schema" => ref } }
        end

        def any_of_documents_content(handler, status, body)
          documents = body.bodies.map { |each| json_api_content(handler, status, each)[JSONAPI::MEDIA_TYPE]["schema"] }
          { JSONAPI::MEDIA_TYPE => { "schema" => OpenAPI.any_of(documents) } }
        end

        def file_content(_handler, _status, body) = { body.type => { "schema" => { "type" => "string", "format" => "binary" } } }

        # The errors the framework itself answers an operation with; they need no `Raises`.
        # @return [Hash{Class => Hash}] error class => its headers, as {Outputs::HeaderSpec#headers}
        def implicit_errors(handler)
          errors = [InternalError]
          errors << Security::NotAuthenticated if Security.requirements(handler.plan.roots).any? { |scheme, _| scheme.refuses? }
          errors << BadRequest if selects?(handler) # an include or fields that do not fit
          # a selection reads the query string, which can fail to parse
          errors << RequestValidationError unless handler.plan.params.empty? && !selects?(handler)
          # Both are answered from the request's headers alone: a 415 also where no body is read.
          errors.push(NotAcceptable, UnsupportedMediaType) if handler.negotiates?
          errors.to_h { |klass| [klass, Runtime::BUILTIN_HEADER_SPECS.fetch(klass).headers] }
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
