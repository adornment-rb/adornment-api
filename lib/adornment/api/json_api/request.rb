# frozen_string_literal: true

module Adornment
  module API
    module JSONAPI
      # `Body[JSONAPI[ArticleInput]]`: a JSON:API request document with one resource, read into an
      # instance of its resource class. The id comes from `data.id` (with `id_attribute: true`, from
      # the attributes when they have one), the attributes from `data.attributes`, and each
      # relationship from its linkage: the related resource's object in `included`, or only its id
      # when the document does not include it. A member the client did not send takes the field's
      # default; `default: Unset` tells it apart from one sent as null.
      #
      # Member names are in the body's casing ({Casing}), the attributes' nested models too.
      # Errors are located in the document (`["body", "data", "attributes", "title"]`,
      # `["body", "included", 0, "attributes", "name"]`).
      #
      # `JSONAPI[ArticleInput, lenient: true]` reads documents that bend the specification: any
      # `data.type` is accepted, and a to-many relationship takes every included resource of its
      # type, linked or not.
      class RequestAdapter
        # @return [Boolean]
        def self.handles?(schema) = schema.is_a?(Document)

        # Where the parts of a read resource are in the document: `attributes` and `id` are paths,
        # `related` is relationship key => a Place, or an Array of them.
        Place = Data.define(:id, :attributes, :members, :related) # rubocop:disable Lint/DataDefineOverride -- JSON:API calls them members

        # @return [Class] the resource class
        attr_reader :model
        # @return [Boolean]
        attr_reader :lenient
        # @return [Symbol, nil] the document's casing ({Casing}); nil: the declared names
        attr_reader :casing

        # @param document [Document]
        # @param casing [Symbol, nil]
        # @raise [Model::DefinitionError]
        def initialize(document, casing = nil)
          @model = document.schema
          @lenient = document.lenient
          @casing = casing
          @reader = ModelAdapter.new(@model, casing: casing).reader # compiled now; reads String keys
          JSONAPI.definition(@model, casing)
          freeze
        end

        # @param casing [Symbol, nil]
        # @return [RequestAdapter] this adapter with its member names in `casing`
        def with_casing(casing) = casing == @casing ? self : RequestAdapter.new(Document.new(schema: @model, lenient: @lenient), casing)

        def direction = :input
        def default_name = @model.name&.gsub("::", ".")
        def identity = [@model, @lenient, @casing]

        # @param input [Hash] the parsed document
        # @return [Schema::Result] the resource instance
        def validate(input)
          reader = Reading.new(input, @lenient, @casing)
          values, place = reader.primary(@model)
          return failure(reader.issues.uniq) unless reader.issues.empty? # a resource linked twice fails once

          result = @reader.validate(values)
          return API::Schema::Result.new(value: result, issues: ModelAdapter::NO_ISSUES) unless result.instance_of?(Model::Failure)

          # A resource linked twice (one in `included`) fails once.
          failure(result.errors.map { |error| ModelAdapter.issue(error).with(path: RequestAdapter.path(@model, place, error.path, @casing)) }.uniq)
        end

        # @param rest [Array<Symbol, String, Integer>] a path in the action's terms (`[:title]`, a
        #   relationship `[:tags]`, one link of a to-many relationship `[:tags, 0]`)
        # @return [Array<String, Integer>, nil] where it is in the document; nil inside a related
        #   resource (where it is depends on the document)
        def locate(rest)
          return [] if rest.empty?

          walked = Runtime::PointerResolver.walk({ kind: :dto, class: @model }, rest, @casing) or return nil
          definition = JSONAPI.definition(@model, @casing)
          relationship = definition.relationships.find { |each| each.key == walked.first }
          if relationship
            return ["data", "relationships", walked.first] if walked.size == 1
            return ["data", "relationships", walked.first, "data", walked[1]] if relationship.many && walked.size == 2 && walked[1].is_a?(Integer)

            return nil
          end
          return %w[data id] if rest.first.to_sym == definition.id && !definition.id_attribute?

          ["data", "attributes", *walked]
        end

        # @api private
        # @param path [Array] an error's path in the resource class (its keys in the casing)
        # @param casing [Symbol, nil]
        # @return [Array] the same place in the document
        def self.path(model, place, path, casing = nil)
          return place.attributes if path.empty?

          definition = JSONAPI.definition(model, casing)
          name, *rest = path
          relationship = definition.relationships.find { |each| each.key == name.to_s }
          if relationship
            related = place.related[relationship.key]
            related = related[rest.shift] if related.is_a?(Array) && rest.first.is_a?(Integer)
            return path(relationship.target, related, rest, casing) if related.is_a?(Place)

            return [*place.members, :relationships, name, *rest]
          end
          return place.id if definition.keys.fetch(definition.id).to_sym == name && rest.empty?

          [*place.attributes, *path]
        end

        private

        def failure(issues) = API::Schema::Result.new(value: nil, issues: issues.freeze)

        # The included resources of one document, found by what a resource identifier names and,
        # for a lenient document, by type. A resource without an id has no name: no identifier
        # finds it. Of two with one type and id the first is the one found, and the second is in
        # {#duplicates}: the specification allows one resource object for a type and id.
        class Included
          NONE = [].freeze
          private_constant :NONE

          # What is wrong with a resource in {#duplicates}.
          TWICE = "Input should include a resource once: an earlier one has this type and id"

          # @return [Array<Integer>] where the resources are whose type and id an earlier one has: the
          #   first repeat of each, so a resource sent a thousand times is one entry
          attr_reader :duplicates

          # @param items [Array<Hash>]
          # @param by_type [Boolean] whether {#of_type} is asked
          def initialize(items, by_type:)
            @items = items
            @by_identity = {} # type => { id => index }
            @by_type = {} # type => [index]
            @duplicates = NONE
            items.each_with_index do |item, index|
              type = item["type"]
              (@by_type[type] ||= []) << index if by_type
              id = item["id"]
              next if id.nil?

              ids = (@by_identity[type] ||= {})
              (first = ids[id = id.to_s]) ? repeated(first, index) : ids[id] = index
            end
          end

          # @return [Integer]
          def size = @items.size

          # @return [Hash] the resource object at `index`
          def [](index) = @items[index]

          # @return [Hash{Symbol => Object}] the type and id of the resource at `index`
          def named(index) = { type: @items[index]["type"], id: @items[index]["id"] }

          # @return [Integer, nil] where the resource of this type and id is
          def index(type, id) = id.nil? ? nil : @by_identity[type]&.[](id.to_s)

          # @return [Array<Integer>] where the resources of this type are
          def of_type(type) = @by_type.fetch(type, NONE)

          private

          def repeated(first, index)
            return if (@repeated ||= {}).key?(first)

            @repeated[first] = true
            @duplicates = [] if @duplicates.equal?(NONE)
            @duplicates << index
          end
        end

        # One document being read: its values as the resource class takes them (String keys), and
        # where each was.
        class Reading
          # The value and the place of a resource that was not read.
          NOTHING = [nil, nil].freeze
          private_constant :NOTHING

          # @return [Array<Schema::Issue>] what is wrong with the document itself
          attr_reader :issues

          def initialize(document, lenient, casing = nil)
            @document = document
            @lenient = lenient
            @casing = casing
            @issues = []
          end

          # @return [Array(Hash, Place), nil]
          def primary(model)
            return missing([:data]) unless @document.key?("data")

            data = @document["data"]
            return wrong("model_attributes_type", ModelAdapter::MODEL_MESSAGE, [:data], data) unless data.is_a?(Hash)

            @included = Included.new(included, by_type: @lenient)
            @limit = Limits::RESOURCES + (Limits::RESOURCES_PER_INCLUDED * @included.size)
            @read = 0
            @max_depth = {}.compare_by_identity
            unless @lenient
              check_type(JSONAPI.definition(model, @casing).type, data)
              @included.duplicates.each { |index| wrong("duplicate_resource", Included::TWICE, [:included, index], nil, @included.named(index)) }
            end
            catch(:too_many) { resource(model, data, [:data], [], 0) }
          end

          private

          # @return [nil]
          def wrong(type, message, path, input, ctx = nil)
            @issues << API::Schema::Issue.new(type: type, path: path, message: message, input: input, ctx: ctx)
            nil
          end

          def missing(path) = wrong("missing", "Field required", path, nil)

          def check_type(expected, data)
            return missing(%i[data type]) unless data.key?("type")

            return if data["type"] == expected

            wrong("literal_error", "Input should be '#{expected}'", %i[data type], data["type"], { expected: "'#{expected}'" })
          end

          # @return [Array<Hash>] the included resource objects ([] when there are none)
          def included
            list = @document["included"]
            return [] if list.nil?

            unless list.is_a?(Array)
              wrong("list_type", "Input should be a valid list", [:included], list)
              return []
            end
            list.each_with_index do |item, index|
              wrong("model_attributes_type", ModelAdapter::MODEL_MESSAGE, [:included, index], item) unless item.is_a?(Hash)
            end
            list.grep(Hash).size == list.size ? list : []
          end

          # @param open [Array<Integer>] the included resources being read (a cycle ends with an id)
          # @param depth [Integer] how many resources this one is inside
          # @return [Array(Hash, Place), nil] nil when it is nested deeper than its class allows
          def resource(model, object, base, open, depth)
            count
            definition = JSONAPI.definition(model, @casing)
            values = member(object, "attributes", base).except(*definition.relationships.map(&:key))
            links = member(object, "relationships", base)
            id = definition.keys.fetch(definition.id)
            in_attributes = definition.id_attribute? && values.key?(id)
            unless in_attributes
              values.delete(id)
              values[id] = object["id"] if object.key?("id")
            end
            return too_deep(model, values, base) if depth > max_depth(model)

            related = {}
            definition.relationships.each do |relationship|
              found, places = relationship(relationship, links, base, open, depth)
              next if places.nil?

              values[relationship.key] = found
              related[relationship.key] = places
            end
            [values, Place.new(id: in_attributes ? [*base, :attributes, id.to_sym] : [*base, :id], attributes: [*base, :attributes],
                               members: base, related: related)]
          end

          # Every resource read counts, once for each chain of relationships that leads to it.
          def count
            return if (@read += 1) <= @limit

            wrong("too_many_resources", "Input should take at most #{@limit} resource reads: a resource is read once " \
                                        "for every chain of relationships that leads to it", [:included], nil, { max_resources: @limit })
            throw :too_many
          end

          # A model reports the same for input nested deeper than its `max_depth`: reading stops here,
          # where the model would.
          # @return [Float, Integer] infinity for a class that cannot nest inside itself
          def max_depth(model)
            @max_depth[model] ||= model.schema[:recursive] ? model.schema[:config].fetch(:max_depth) : Float::INFINITY
          end

          def too_deep(model, values, base)
            ctx = { max_depth: max_depth(model) }
            wrong("depth_exceeded", format(Model::Messages::TEXT.fetch(:depth_exceeded), ctx), [*base, :attributes], values, ctx)
          end

          # @return [Hash] the object's member (empty when it is not sent)
          def member(object, name, base)
            value = object[name]
            return {} if value.nil?
            return value if value.is_a?(Hash)

            wrong("model_attributes_type", ModelAdapter::MODEL_MESSAGE, [*base, name.to_sym], value)
            {}
          end

          # @return [Array(Object, Object), nil] the related values and their places; nil when the
          #   document has nothing for the relationship
          def relationship(relationship, links, base, open, depth)
            path = [*base, :relationships, relationship.key.to_sym]
            if @lenient && relationship.many
              indexes = @included.of_type(JSONAPI.definition(relationship.target, @casing).type) - open
              return indexes.map { |index| at(relationship.target, index, open, depth) || NOTHING }.transpose unless indexes.empty?
            end
            return nil unless links.key?(relationship.key)

            object = links[relationship.key]
            return wrong("model_attributes_type", ModelAdapter::MODEL_MESSAGE, path, object) unless object.is_a?(Hash)
            return nil unless object.key?("data") # links or meta only: not a change

            data = object["data"]
            path = [*path, :data]
            return linked(relationship.target, data, path, open, depth) unless relationship.many
            return wrong("list_type", "Input should be a valid list", path, data) unless data.is_a?(Array)

            pairs = data.each_with_index.map { |identifier, index| linked(relationship.target, identifier, [*path, index], open, depth) }
            pairs.empty? ? [[], []] : pairs.map { |pair| pair || NOTHING }.transpose
          end

          # The resource a resource identifier names.
          def linked(target, identifier, path, open, depth)
            return [nil, path] if identifier.nil?
            return wrong("model_attributes_type", ModelAdapter::MODEL_MESSAGE, path, identifier) unless identifier.is_a?(Hash)

            type = JSONAPI.definition(target, @casing).type
            unless identifier["type"] == type
              return wrong("literal_error", "Input should be '#{type}'", [*path, :type], identifier["type"], { expected: "'#{type}'" })
            end

            index = @included.index(type, identifier["id"])
            return at(target, index, open, depth) if index && !open.include?(index)

            resource(target, identifier.slice("id"), path, open, depth + 1)
          end

          def at(target, index, open, depth) = resource(target, @included[index], [:included, index], [*open, index], depth + 1)
        end
      end
    end
  end
end
