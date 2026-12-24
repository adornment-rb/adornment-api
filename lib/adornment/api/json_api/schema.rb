# frozen_string_literal: true

module Adornment
  module API
    module JSONAPI
      # OpenAPI components of JSON:API documents, from the resource classes' IR:
      # `<Name>Resource` (a resource object: `type` as a constant, `id` as a String,
      # `attributes` without the id field, `relationships` with linkage, the declared `meta`),
      # `<Name>Document` (primary data: the resource or null) and `<Name>CollectionDocument`
      # (an Array of resources). `included` lists every resource reachable through
      # relationships. Attributes and relationships are not required: sparse fieldsets may omit
      # them, and a to-many relationship that was not loaded has no linkage.
      # @api private
      module Schema
        SUFFIXES = { resource: "Resource", document: "Document", collection: "CollectionDocument", request: "RequestDocument",
                     lenient_request: "RequestDocument", request_resource: "RequestResource" }.freeze

        NULL = { "type" => "null" }.freeze

        class << self
          # @return [String] the component name of `kind`
          def name(base, kind) = "#{base}#{SUFFIXES.fetch(kind)}"

          # @param components [OpenAPI::Components]
          # @param kind [Symbol] a key of {SUFFIXES}
          # @param casing [Symbol, nil] the documents' casing (nil: the declared names)
          # @return [Hash]
          # @param meta [Class, nil] a document's declared meta
          def build(components, model, kind, casing = nil, meta = nil)
            case kind
            when :resource then resource(components, model, casing)
            when :request_resource then request_resource(components, model, casing)
            when :request, :lenient_request then request(components, model, kind == :lenient_request, casing)
            else document(components, model, kind == :collection, casing, meta)
            end
          end

          private

          # What {RequestAdapter} reads: one resource object, and the related ones in `included`.
          def request(components, model, lenient, casing)
            data = request_resource(components, model, casing).except("title")
            type = JSONAPI.definition(model, casing).type
            data["properties"] = data["properties"].merge("type" => { "type" => "string", "examples" => [type] }) if lenient
            properties = { "data" => data }
            # A related resource the document only links to (an id, nothing else read) is not
            # listed: a copy of it in `included` would carry nothing. A lenient document reads
            # every included resource of a to-many relationship's type, so it lists them all.
            related = reachable(model).select { |klass| lenient || carries_data?(klass, casing) }
                                      .map { |klass| components.json_api_ref(klass, :request_resource, casing: casing) }
            properties["included"] = { "type" => "array", "items" => OpenAPI.any_of(related) } unless related.empty?
            { "type" => "object", "title" => "#{components.model_generator.short_name(model)}RequestDocument",
              "properties" => properties, "required" => ["data"] }
          end

          # A relationship of a request: its linkage. A resource that is only linked is read from its
          # id alone, so one whose class requires more must be in `included`; a schema cannot tie an
          # identifier to an included resource, so the relationship says it.
          def request_relationship(model, relationship, casing)
            schema = object({ "data" => linkage(model, relationship, casing) }, ["data"]).merge(said(field(model, relationship.name)))
            target = JSONAPI.definition(relationship.target, casing)
            required = relationship.target.schema[:fields].select { |field| field[:required] && field[:name] != target.id }
            return schema if required.empty?

            names = required.map { |field| "`#{target.keys.fetch(field[:name])}`" }.join(", ")
            rule = "A linked resource is read from `included`; one that is not there is read from its id alone. " \
                   "`#{target.type}` requires #{names}: include each resource linked here."
            schema.merge("description" => [schema["description"], rule].compact.join("\n\n"))
          end

          def carries_data?(model, casing)
            definition = JSONAPI.definition(model, casing)
            !definition.attributes.empty? || !definition.relationships.empty?
          end

          def request_resource(components, model, casing)
            definition = JSONAPI.definition(model, casing)
            generator = components.model_generator(casing)
            fields = model.schema[:fields]
            id = field(model, definition.id)
            keys = definition.keys
            required = definition.attributes.select { |field| field[:required] && !field.equal?(id) }
            attributes = object(definition.attributes.to_h { |field| [keys.fetch(field[:name]), generator.property(field, :input)] },
                                required.map { |field| keys.fetch(field[:name]) })
            needed = fields.select { |field| field[:required] }.map { |field| field[:name] }
            relationships = object(definition.relationships.to_h { |each| [each.key, request_relationship(model, each, casing)] },
                                   definition.relationships.select { |each| needed.include?(each.name) }.map(&:key))
            # an id is a String in a document, whatever the field reads it into; a String field keeps its constraints
            id_schema = id[:type][:kind] == :string ? generator.property(id, :input) : written_id(id)
            properties = { "type" => { "const" => definition.type }, "id" => id_schema }
            properties["attributes"] = attributes unless definition.attributes.empty?
            properties["relationships"] = relationships unless definition.relationships.empty?
            required = ["type"]
            required << "id" if id[:required] && !definition.id_attribute?
            required += %w[attributes relationships].select { |member| properties[member]&.key?("required") }
            object(properties, required).merge("title" => "#{generator.short_name(model)}RequestResource", **described(model))
          end

          # An id as every document writes it, with what its field says of itself.
          def written_id(id)
            schema = { "type" => id[:type][:nullable] ? %w[string null] : "string", **said(id) }
            schema["examples"] = id[:examples].map { |example| example&.to_s } if id[:examples]
            schema
          end

          def field(model, name) = model.schema[:fields].find { |field| field[:name] == name }

          # What a field says of itself (adornment-model's `Field title:, description:, deprecated:`),
          # for a member that is not written from its type.
          def said(field) = field.slice(:title, :description, :deprecated).select { |_, value| value }.transform_keys(&:to_s)

          # What a resource class says of itself (`Adornment::Model[description:]`).
          def described(model) = model.schema.slice(:description).transform_keys(&:to_s)

          def object(properties, required)
            schema = { "type" => "object", "properties" => properties }
            required.empty? ? schema : schema.merge("required" => required)
          end

          # Declared meta is required. Its schema is the model's; other keys stay valid, and are
          # not described (an `additionalProperties` schema makes Swagger UI invent members).
          def document(components, model, collection, casing, meta)
            ref = components.json_api_ref(model, :resource, casing: casing)
            data = collection ? { "type" => "array", "items" => ref } : { "anyOf" => [ref, NULL] }
            reachable = reachable(model).map { |klass| components.json_api_ref(klass, :resource, casing: casing) }
            listed = reachable.empty? ? { "maxItems" => 0 } : { "items" => OpenAPI.any_of(reachable) } # no relationships: nothing to include
            generator = components.model_generator
            properties = { "data" => data, "included" => { "type" => "array", **listed } }
            properties["meta"] = components.model_ref(meta, :output, casing: casing) if meta
            { "type" => "object", "title" => "#{generator.short_name(model)}#{SUFFIXES.fetch(collection ? :collection : :document)}",
              "properties" => properties, "required" => meta ? %w[data meta] : ["data"], "additionalProperties" => false }
          end

          def resource(components, model, casing)
            definition = JSONAPI.definition(model, casing)
            generator = components.model_generator(casing)
            attributes = definition.attributes.to_h { |field| [definition.keys.fetch(field[:name]), generator.property(field, :output)] }
            id = field(model, definition.id)
            relationships = definition.relationships.to_h do |relationship|
              linkage = linkage(model, relationship, casing)
              [relationship.key, { "type" => "object", **said(field(model, relationship.name)), "properties" => { "data" => linkage },
                                   "required" => ["data"], "additionalProperties" => false }]
            end
            properties = { "type" => { "const" => definition.type }, "id" => written_id(id) }
            properties["attributes"] = { "type" => "object", "properties" => attributes, "additionalProperties" => false } unless attributes.empty?
            unless relationships.empty?
              properties["relationships"] = { "type" => "object", "properties" => relationships, "additionalProperties" => false }
            end
            properties["meta"] = components.model_ref(definition.meta.model, :output, casing: casing) if definition.meta
            { "type" => "object", "title" => "#{generator.short_name(model)}Resource", **described(model), "properties" => properties,
              "required" => definition.meta ? %w[type id meta] : %w[type id], "additionalProperties" => false }
          end

          # Resource linkage: an identifier, an identifier or null, or an Array of them.
          def linkage(model, relationship, casing)
            identifier = identifier(JSONAPI.definition(relationship.target, casing).type)
            return { "type" => "array", "items" => identifier } if relationship.many

            field(model, relationship.name)[:type][:nullable] ? { "anyOf" => [identifier, NULL] } : identifier
          end

          # JSON:API lets an identifier carry `meta`; it is not described, since requests ignore
          # it and responses never write it (Swagger UI would show `"meta": {}` in every example).
          def identifier(type)
            { "type" => "object", "properties" => { "type" => { "const" => type }, "id" => { "type" => "string" } }, "required" => %w[type id] }
          end

          # Every resource class reachable from `model` through relationships (`model` itself only
          # when a relationship leads back to it), in a stable order.
          def reachable(model)
            seen = {}.compare_by_identity
            order = []
            stack = JSONAPI.definition(model).relationships.map(&:target).reverse
            until stack.empty?
              klass = stack.pop
              next if seen.key?(klass)

              seen[klass] = true
              order << klass
              stack.concat(JSONAPI.definition(klass).relationships.map(&:target).reverse)
            end
            order
          end
        end
      end
    end
  end
end
