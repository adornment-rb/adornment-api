# frozen_string_literal: true

module Adornment
  module API
    # JSON:API 1.0 responses (https://jsonapi.org/format/1.0/): `Output JSONAPI[ArticleResponse]`
    # (one resource) or `Output JSONAPI[[ArticleResponse]]` (a collection), whose resources
    # are adornment-model classes declared as resources:
    #
    #   class ArticleResponse
    #     include Adornment::Model[]
    #     include Adornment::API::JSONAPI::Resource[type: "articles"]
    #
    #     Field Integer
    #     attr_reader :id                 # the resource id (`id:` names another field)
    #
    #     Field String
    #     attr_reader :title              # an attribute
    #
    #     Field Optional[PersonResponse]
    #     attr_reader :author             # a to-one relationship (nil: empty linkage)
    #
    #     Field Optional[List[CommentResponse]], default: nil
    #     attr_reader :comments           # a to-many relationship (nil: not loaded)
    #   end
    #
    # Member names are the fields' names in the document's casing ({Casing}: `Output ..., casing:`,
    # `Body[..., casing:]` or `App[casing:]`): under `:kebab`, `created_at` is the member
    # `created-at`, in `fields[...]`, `include` and the attributes' own nested models too. A field's
    # `key:` is kept. `Resource[type:, id_attribute: true]` also repeats the
    # id among the attributes, with its own type (JSON:API does not, some clients expect it).
    #
    # The same classes read request documents: `Params article: Body[JSONAPI[ArticleInput]]`
    # gives the action an ArticleInput with the primary data's id and attributes, and its
    # relationships filled in from `included` ({RequestAdapter}).
    #
    # A field whose type is a resource class (`Optional[...]` of one, or a `List[...]` of one) is
    # a relationship; every other field but the id is an attribute (a nested model that is not a
    # resource is a complex attribute). Related resources are validated with the owner, so an
    # included resource always has its data. A to-many relationship holding nil was not loaded:
    # its linkage is omitted, and including it is a server error.
    #
    # The HTTP side:
    # - Media type: responses are `application/vnd.api+json`. A request whose `Content-Type` is
    #   the JSON:API media type with parameters is answered 415; a request whose `Accept` lists
    #   the JSON:API media type only with parameters is answered 406 (JSON:API 1.0, "Server
    #   Responsibilities"). Other requests are served.
    # - Selection: with `Output JSONAPI[...], selection: true`, the `include` and
    #   `fields[TYPE]` query parameters are read, validated against the resource graph before the
    #   action runs (400 Bad Request when they do not fit), documented in OpenAPI, and applied.
    #   The action can read them with {selection} (to preload what is included). Without
    #   `selection: true`, no query parameter is consumed.
    # - The action returns the primary data (a model instance, a Hash or an application object,
    #   an Array of them for `JSONAPI[[Resource]]`, or nil), or a {Response} carrying document and
    #   resource meta, and default include paths and fieldsets.
    # - Meta is declared, with a Model class: `JSONAPI[[Article], meta: PageMeta]` for the
    #   document's, `Resource[type:, meta: ArticleMeta]` for every resource of a type. Declared
    #   meta is required: its fields are validated and written in the document's casing, and other
    #   keys the action passes are written as given (JSON values). Meta that is not declared is not
    #   documented, and returning it is a server error. Relationships carry no meta.
    #
    # Supported: single-resource, collection, empty collection and null primary data; `type` and
    # `id` as Strings, the id field kept out of `attributes`; resource linkage; compound
    # documents through `include` paths (nested with dots), each included resource once, never a
    # second copy of primary data; sparse fieldsets; declared meta; request documents with
    # one resource. Not supported: JSON:API 1.1, relationship endpoints, `links` (none is written,
    # and a request document's are ignored). Errors use the app's error renderer
    # (`App[error_renderer: :json_api]` answers with JSON:API error documents).
    module JSONAPI
      MEDIA_TYPE = "application/vnd.api+json"
      # Rack env key of the validated selection of a request.
      SELECTION_KEY = "adornment.api.json_api.selection"
      FIELDS_KEY = /\Afields\[([^\[\]]+)\]\z/
      # JSON:API member names (letters, digits, `_` and `-` inside).
      MEMBER_NAME = /\A[a-zA-Z0-9](?:[a-zA-Z0-9_-]*[a-zA-Z0-9])?\z/
      # The type kinds whose values the writer dumps ({Model::Casing.dump}, {Model::Shared::Wire.value}); others are
      # written as they are.
      WRITTEN_KINDS = %i[dto list map any any_of].freeze

      # A document problem found while building it: a server error.
      class Error < API::Error; end

      # An `include` or `fields` value that does not fit the resource graph: 400 Bad Request.
      class InvalidSelection < Error; end

      # An included to-many relationship that was not loaded (nil).
      class MissingIncludedData < Error; end

      # Two different representations of one resource (type and id) in one document.
      class ConflictError < Error; end

      # `JSONAPI[ArticleResponse]`, `JSONAPI[[ArticleResponse]]`: the Output (or Body) schema of a
      # JSON:API document whose primary data is one resource, or an Array of them. The model
      # describes the resource; the wrapper is the document envelope and its media type.
      # `lenient: true` applies to request documents (see {RequestAdapter}).
      Document = Data.define(:schema, :lenient, :meta) do
        def initialize(schema:, lenient: false, meta: nil)
          JSONAPI.check_meta!(meta, "JSONAPI[meta:]")
          super
        end

        def inspect = "JSONAPI[#{schema.inspect}#{', lenient: true' if lenient}#{", meta: #{meta.inspect}" if meta}]"
        alias_method :to_s, :inspect
      end

      # What a `JSONAPI[...]` action may return to add to the document: the declared meta of
      # the document (`meta:`, a Hash or a model instance) and of the resources (`resource_meta:`,
      # type => callable given the resource, returning it). `include` and
      # `fields` are defaults: a request's own `include`/`fields[...]` (with `selection: true`)
      # replace them. `conflicts: :first` writes a document in which one included resource has
      # several representations (a service with another percentage in every office): the first one
      # is kept and primary data is written as given, instead of the default `:raise`.
      Response = Data.define(:data, :meta, :include, :fields, :resource_meta, :conflicts) do
        def initialize(data:, meta: nil, include: nil, fields: nil, resource_meta: nil, conflicts: nil) = super
      end

      # Validated `include` paths and sparse fieldsets for one resource graph.
      #
      # @!attribute [r] include
      #   @return [Hash{Symbol => Hash}] the include tree: relationship name => nested tree
      # @!attribute [r] fields
      #   @return [Hash{String => Array<String>}, nil] resource type => member names
      Selection = Data.define(:include, :fields) do
        def include? = !include.empty?
      end

      NONE = {}.freeze
      EMPTY_SELECTION = Selection.new(include: NONE, fields: nil)

      # A resource declaration: its type, the field that holds its id, and whether that field is an
      # attribute too.
      Declaration = Data.define(:type, :id, :id_attribute, :meta)

      # One relationship of a resource: its field, related class, and whether it is to-many.
      # `member` is `key` as a Symbol, the key a written document uses.
      Relationship = Data.define(:name, :key, :target, :many, :member)

      # How the writer writes one attribute (built once per class and casing): the field's Ruby
      # name, its member name (`key`) and that name as a Symbol (`member`), its type node, and
      # whether its values are written as they are (`plain`: no nested model, list, map or Any).
      # @api private
      AttributeWrite = Data.define(:name, :key, :member, :type, :plain)

      # The compiled view of a resource class in a casing (built once per class and casing):
      # `keys` is each field's member name (Ruby name => String); `writes` the {AttributeWrite}
      # of each attribute; `meta` the output adapter of its declared meta, or nil.
      # @api private
      Definition = Data.define(:type, :id, :attributes, :relationships, :members, :keys, :casing, :meta, :writes) do # rubocop:disable Lint/DataDefineOverride -- JSON:API calls them members
        def relationship(name) = relationships.find { |r| r.name == name }

        # @return [Boolean] whether the id is an attribute too
        def id_attribute? = attributes.any? { |field| field[:name] == id }
      end

      # `include Adornment::API::JSONAPI::Resource[type: "articles", id: :id]` in a Model class
      # (after `include Adornment::Model[...]`): declares it a JSON:API resource.
      class Resource < Module
        # @param type [String] the resource type
        # @param id [Symbol] the field holding the id
        # @param id_attribute [Boolean] whether the id is repeated among the attributes
        # @param meta [Class, nil] a Model class: the meta every resource of the type carries
        # @raise [ArgumentError]
        def self.[](type:, id: :id, id_attribute: false, meta: nil) = new(type, id, id_attribute, meta)

        # @return [Declaration]
        attr_reader :declaration

        def initialize(type, id, id_attribute = false, meta = nil) # rubocop:disable Style/OptionalBooleanParameter -- called by {.[]}
          super()
          unless type.is_a?(String) && MEMBER_NAME.match?(type)
            raise ArgumentError, "Resource[type:] must be a JSON:API member name, got #{type.inspect}"
          end
          raise ArgumentError, "Resource[id:] must be a field name (a Symbol), got #{id.inspect}" unless id.is_a?(Symbol)

          raise ArgumentError, "Resource[id_attribute:] must be true or false" unless [true, false].include?(id_attribute)

          JSONAPI.check_meta!(meta, "Resource[meta:]")
          @declaration = Declaration.new(type: type.dup.freeze, id: id, id_attribute: id_attribute, meta: meta)
          freeze
        end

        def inspect
          "Adornment::API::JSONAPI::Resource[type: #{@declaration.type.inspect}, id: #{@declaration.id.inspect}" \
            "#{", meta: #{@declaration.meta.inspect}" if @declaration.meta}]"
        end
        alias to_s inspect

        private

        def included(base)
          super
          raise ArgumentError, "#{inspect} goes in a Model class (include Adornment::Model[...] first), not #{base.inspect}" unless Model.model?(base)

          base.instance_variable_set(:@__json_api_resource, @declaration)
        end

        def extend_object(_base) = raise(ArgumentError, "use include #{inspect}, not extend")
        def prepend_features(_base) = raise(ArgumentError, "use include #{inspect}, not prepend")
      end

      @lock = Mutex.new
      @definitions = {}.compare_by_identity

      class << self
        # @param schema [Class, Array(Class)] a resource class, or `[Resource]`
        # @param lenient [Boolean] how a request document is read (see {RequestAdapter})
        # @param meta [Class, nil] a Model class: the document's meta (an Output's only)
        # @return [Document]
        def [](schema, lenient: false, meta: nil)
          Document.new(schema: schema.is_a?(Array) ? schema.dup.freeze : schema, lenient: lenient, meta: meta)
        end

        # @raise [ArgumentError] unless `meta` is nil or a Model class
        # @api private
        def check_meta!(meta, where)
          return if meta.nil? || Model.model?(meta)

          raise ArgumentError, "#{where} takes a Model class (the meta's fields), got #{meta.inspect}"
        end

        # @return [Selection, nil] the request's validated selection
        #   (`Params request: Request`, then `JSONAPI.selection(request)`)
        def selection(request) = request.env[SELECTION_KEY]

        # @param klass [Object]
        # @return [Declaration, nil] the resource declaration of a Model class (inherited)
        def resource(klass)
          return nil unless Model.model?(klass)

          klass.ancestors.each do |mod|
            declaration = mod.instance_variable_get(:@__json_api_resource) if mod.is_a?(Class)
            return declaration if declaration
          end
          nil
        end

        # @param klass [Class] a resource class
        # @param casing [Symbol, nil] the document's casing (nil: the declared names)
        # @return [Definition]
        # @raise [Model::DefinitionError] unless it is a resource usable in documents (in the casing)
        def definition(klass, casing = nil)
          # Read without the lock: a definition is stored only once it is built, and a document
          # asks for one several times per resource.
          @definitions[klass]&.[](casing) ||
            @lock.synchronize { (@definitions[klass] ||= {})[casing] ||= build_definition(klass, casing) }
        end

        # One document for `data`: a resource instance (or a Hash or application object, read
        # and validated as `model`), an Array of them (a collection), or nil (null primary data).
        # @param meta_model [Class, ModelAdapter, nil] the document's declared meta: `meta` is
        #   required with it, and an error without it
        # @return [Hash{Symbol => Object}] JSON-compatible
        # @raise [InvalidSelection, MissingIncludedData, ConflictError, ResponseValidationError]
        def serialize(data, model:, collection:, include: nil, fields: nil, meta: nil, meta_model: nil, resource_meta: nil,
                      conflicts: :raise, what: "data", casing: nil)
          raise ArgumentError, "conflicts must be :raise or :first, got #{conflicts.inspect}" unless %i[raise first].include?(conflicts)

          items = if collection
                    raise ArgumentError, "a collection needs an Array, got nil" if data.nil?

                    data.is_a?(Array) ? data : data.to_ary
                  else
                    data.nil? ? [] : [data]
                  end
          selection = select(model, include: include, fields: fields, casing: casing)
          instances = items.each_with_index.map { |item, index| instance(model, item, collection ? "#{what} item #{index}" : what) }
          meta_model = ModelAdapter.new(meta_model, :output, casing: casing) if meta_model && !meta_model.is_a?(ModelAdapter)
          if meta_model
            meta = Writer.declared_meta(meta_model, meta, "#{what} meta")
          elsif !meta.nil?
            raise Error, "#{what} returned meta, but the document declares none (JSONAPI[..., meta: Model])"
          end
          writer = Writer.new(selection, casing: casing, resource_meta: resource_meta, conflicts: conflicts)
          primary = writer.primary(instances)
          document(collection ? primary : primary.first, selection.include? ? writer.included : nil, meta)
        end

        # Validates `include` and `fields` against `model`'s relationship graph before anything is
        # traversed; member names are in `casing`.
        # @return [Selection]
        # @raise [InvalidSelection]
        def select(model, include: nil, fields: nil, casing: nil)
          return EMPTY_SELECTION if include.nil? && fields.nil?

          Selection.new(include: include_tree(model, include, casing), fields: fieldsets(model, fields, casing))
        end

        # An error document: `{ errors: [...] }`, never with `data`.
        # @param errors [Array<Hash>] error objects (`status`, `code`, `title`, `detail`, `source`, `meta`, ...)
        # @return [Hash]
        def errors(errors, meta: nil)
          raise ArgumentError, "errors: must be a non-empty Array of Hashes" unless errors.is_a?(Array) && !errors.empty? && errors.all?(Hash)

          out = { errors: errors }
          out[:meta] = Writer.meta(meta, "meta") if meta
          out
        end

        # @return [NotAcceptable, UnsupportedMediaType, nil] the error to answer with, or nil when
        #   the request is acceptable
        def negotiate(env)
          content_type = env["CONTENT_TYPE"]
          return UnsupportedMediaType.new if content_type && parameters?(content_type, MEDIA_TYPE) == true

          accept = env["HTTP_ACCEPT"]
          return nil unless accept

          ranges = accept.split(",").map { |range| parameters?(range, MEDIA_TYPE) }.compact # false: one without parameters
          return nil if ranges.empty? || ranges.include?(false)

          NotAcceptable.new
        end

        # Reads `include` and `fields[TYPE]` from the query string (repeated values are joined, as
        # one comma-separated list).
        # @return [Array(Object, Hash)] include, fields (nil when absent)
        # @raise [InvalidSelection] when the query string cannot be parsed
        def query_selection(env)
          query = Runtime::Sources.query(env)
          raise InvalidSelection, query.issue.message if query.is_a?(Runtime::Sources::Failure)

          include = query["include"]
          include = include.join(",") if include.is_a?(Array)
          fields = nil
          query.each do |key, value|
            unless key.valid_encoding? # no pattern reads it
              raise InvalidSelection, "fields: a resource type must be UTF-8 text" if key.b.start_with?("fields[")

              next
            end
            match = FIELDS_KEY.match(key) or next
            (fields ||= {})[match[1]] = value.is_a?(Array) ? value.join(",") : value.to_s
          end
          [include, fields]
        end

        # Every resource type a document of `model` may hold => its attribute and relationship
        # names (what `fields[TYPE]` may list), the model's own type first, then the others
        # nearest first.
        # @param casing [Symbol, nil]
        # @return [Hash{String => Array<String>}]
        # @api private
        def reachable_members(model, casing = nil)
          out = {}
          seen = {}.compare_by_identity
          queue = [model]
          until queue.empty?
            klass = queue.shift
            next if seen.key?(klass)

            seen[klass] = true
            definition = definition(klass, casing)
            out[definition.type] = ((out[definition.type] || []) | definition.members)
            definition.relationships.each { |relationship| queue << relationship.target }
          end
          out
        end

        private

        # @return [Boolean, nil] nil when `range` is not `type`; else whether it has parameters
        def parameters?(range, type)
          media, *params = range.split(";").map(&:strip)
          return nil unless media.casecmp?(type) # rubocop:disable Style/ReturnNilInPredicateMethodDefinition -- nil: another type

          params.reject { |param| param.empty? || param.match?(/\Aq\s*=/i) }.any? # `q` is Accept's own weight
        end

        def instance(model, item, what)
          result = model.validate_attributes(item)
          Outputs.invalid!(what, result.errors.map { |error| ModelAdapter.issue(error) }) if result.failure?
          result
        end

        def document(data, included, meta)
          out = { data: data }
          out[:included] = included if included
          out[:meta] = meta if meta
          out
        end

        def build_definition(klass, casing)
          label = klass.name || klass.inspect
          declaration = resource(klass) or
            raise Model::DefinitionError, "#{label} is not a resource: include Adornment::API::JSONAPI::Resource[type: ...]"

          klass.__model_compile_attributes! # requests compile nothing
          fields = klass.schema[:fields]
          id = fields.find { |field| field[:name] == declaration.id } or
            raise Model::DefinitionError, "#{label}: the resource id field #{declaration.id} is not a field of #{label}"
          raise Model::DefinitionError, "#{label}: the resource id field #{declaration.id} must be an Integer or a String" unless id?(id[:type])

          ModelAdapter.cased(klass, casing) if casing # compiles the casing, with every class it reaches
          keys = fields.to_h { |field| [field[:name], Model::Casing.key(klass, field, casing).freeze] }.freeze
          attributes = []
          relationships = []
          fields.each do |field|
            if field.equal?(id)
              attributes << field if declaration.id_attribute
              next
            end

            name = keys.fetch(field[:name])
            raise Model::DefinitionError, "#{label}: field #{name} is not a JSON:API member name" unless MEMBER_NAME.match?(name)
            if %w[type id].include?(name)
              raise Model::DefinitionError, "#{label}: a field named #{name} would clash with the resource object's own #{name}"
            end

            target, many = related(field[:type])
            if target
              relationships << Relationship.new(name: field[:name], key: name.freeze, target: target, many: many,
                                                member: name.to_sym)
            else
              check_attribute!(label, field[:type], {}.compare_by_identity, casing)
              attributes << field
            end
          end
          members = (attributes.map { |field| keys.fetch(field[:name]) } + relationships.map(&:key)).freeze
          meta = declaration.meta && ModelAdapter.new(declaration.meta, :output, casing: casing) # compiled now
          writes = attributes.map do |field|
            key = keys.fetch(field[:name])
            AttributeWrite.new(name: field[:name], key: key, member: key.to_sym, type: field[:type],
                               plain: !WRITTEN_KINDS.include?(field[:type][:kind]))
          end
          Definition.new(type: declaration.type, id: declaration.id, attributes: attributes.freeze, relationships: relationships.freeze,
                         members: members, keys: keys, casing: casing, meta: meta, writes: writes.freeze)
        end

        # An Integer or a String, or either (`AnyOf[String, Integer]`). It may be Optional: a request
        # for a new resource has no id, and a nil id is written as null.
        def id?(node)
          nodes = node[:kind] == :any_of ? node[:members].map(&:node) : [node]
          nodes.all? { |each| %i[integer string].include?(each[:kind]) }
        end

        # @return [Array(Class, Boolean), nil] the related resource class and whether to-many
        def related(node)
          return [node[:class], false] if node[:kind] == :dto && resource(node[:class])
          return [node[:item][:class], true] if node[:kind] == :list && node[:item][:kind] == :dto && !node[:item][:nullable] &&
                                                resource(node[:item][:class])

          nil
        end

        # Complex attribute values may not hold `relationships` or `links` members.
        def check_attribute!(label, node, seen, casing)
          case node[:kind]
          when :list then check_attribute!(label, node[:item], seen, casing)
          when :map then check_attribute!(label, node[:value], seen, casing)
          when :dto
            klass = node[:class]
            return if seen.key?(klass)

            seen[klass] = true
            klass.schema[:fields].each do |field|
              key = Model::Casing.key(klass, field, casing)
              if %w[relationships links].include?(key)
                raise Model::DefinitionError, "#{label}: attribute type #{klass.name || klass.inspect} has a member named " \
                                              "#{key}, which JSON:API forbids inside attributes"
              end
              check_attribute!(label, field[:type], seen, casing)
            end
          end
        end

        def include_tree(model, include, casing)
          paths = case include
                  when nil then []
                  when String then text(include, "include").split(",")
                  when Array then include.flat_map { |path| text(path.to_s, "include").split(",") }
                  else raise InvalidSelection, "include must be a String or an Array of Strings, got #{include.inspect}"
                  end
          raise InvalidSelection, "include lists #{paths.size} paths, more than #{Limits::INCLUDE_PATHS}" if paths.size > Limits::INCLUDE_PATHS

          tree = {}
          paths.each do |path|
            path = path.strip
            next if path.empty?

            node = tree
            klass = model
            segments = path.split(".", Limits::INCLUDE_DEPTH + 2)
            if segments.size > Limits::INCLUDE_DEPTH
              raise InvalidSelection, "include path #{"#{path[0, 40]}...".inspect} follows more than #{Limits::INCLUDE_DEPTH} relationships"
            end

            segments.each do |segment|
              definition = definition(klass, casing)
              relationship = definition.relationships.find { |r| r.key == segment || r.name.name == segment }
              raise InvalidSelection, "include path #{path.inspect}: #{definition.type} has no relationship #{segment.inspect}" unless relationship

              node = (node[relationship.name] ||= {})
              klass = relationship.target
            end
          end
          deep_freeze(tree)
        end

        # @return [String] `value`
        # @raise [InvalidSelection] for bytes that are not text: nothing can be looked up by them
        def text(value, what)
          raise InvalidSelection, "#{what} must be UTF-8 text" unless value.valid_encoding?

          value
        end

        def deep_freeze(tree)
          tree.each_value { |subtree| deep_freeze(subtree) }
          tree.freeze
        end

        def fieldsets(model, fields, casing)
          return nil if fields.nil?
          raise InvalidSelection, "fields must be a Hash of resource type => member names, got #{fields.inspect}" unless fields.is_a?(Hash)

          members = reachable_members(model, casing)
          fields.to_h do |type, names|
            type = text(type.to_s, "fields: a resource type")
            known = members[type] or raise InvalidSelection, "fields[#{type}]: #{type} is not a resource type of this document"
            list = case names
                   when String then text(names, "fields[#{type}]").split(",").map(&:strip).reject(&:empty?)
                   when Array then names.map(&:to_s)
                   else raise InvalidSelection, "fields[#{type}] must be a String or an Array of Strings, got #{names.inspect}"
                   end
            unknown = list - known
            raise InvalidSelection, "fields[#{type}]: unknown member#{'s' if unknown.size > 1} #{unknown.join(', ')}" unless unknown.empty?

            [type, list.uniq.freeze]
          end.freeze
        end
      end
    end
  end
end

require_relative "json_api/writer"
require_relative "json_api/request"
require_relative "json_api/schema"
