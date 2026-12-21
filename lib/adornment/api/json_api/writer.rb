# frozen_string_literal: true

module Adornment
  module API
    module JSONAPI
      # Writes the resource objects of one document from validated resource instances. Lives for
      # one document only: its identity maps are never shared.
      #
      # Traversal follows the validated include tree only, so it is finite whatever the graph:
      # each (resource, include subtree) pair is visited once, which also ends cycles. Each
      # identity (type, id) is written once; a resource already in primary data is never
      # included. Reaching an identity again with a different resource object raises
      # {ConflictError}, since the document would otherwise depend on traversal order; a to-many
      # relationship one of them did not load (nil) is not a difference. With `conflicts: :first`
      # the first representation is kept, and primary data is written as given.
      # @api private
      class Writer
        class << self
          # Declared meta: its fields read (from a Hash, a model instance or an application object),
          # validated and written in the adapter's casing; the other keys of a Hash written as given.
          # @param adapter [ModelAdapter] the meta's output adapter
          # @return [Hash{String => Object}]
          # @raise [Error, ResponseValidationError]
          def declared_meta(adapter, value, where)
            model = adapter.model
            raise Error, "#{where} is declared (#{model.name || model.inspect}) and must be given" if value.nil?

            extras = NONE
            if value.is_a?(Hash)
              names = model.schema[:fields].to_h { |field| [field[:name].to_s, true] }
              value, extras = value.partition { |key, _| names.key?(key.to_s) }.map(&:to_h)
            end
            result = adapter.serialize(value)
            Outputs.invalid!(where, result.issues) unless result.success?

            out = result.value.transform_keys(&:to_s)
            meta(extras, where).each do |key, extra|
              key = key.to_s
              raise Error, "#{where}: #{key} is the member of a declared field; pass the field by its Ruby name" if out.key?(key)

              out[key] = extra
            end
            out
          end

          # @return [Hash] a validated meta object
          def meta(value, where)
            unless value.is_a?(Hash) && Model::JSONSchema.json_value?(value)
              raise ArgumentError, "#{where} must be a Hash of JSON values, got #{value.inspect}"
            end

            value
          end
        end

        def initialize(selection, resource_meta:, conflicts: :raise, casing: nil)
          @first = conflicts == :first
          @casing = casing
          @include = selection.include
          @fields = selection.fields
          @resource_meta = resource_meta || NONE
          @written = {}    # [type, id] => resource object
          @instances = {}  # [type, id] => instance
          @included = []
          @visited = {}
        end

        # @return [Array<Hash>] the primary resource objects; traverses the include tree
        def primary(instances)
          objects = instances.map do |instance|
            key = identity(instance)
            object = resource(instance)
            if @written.key?(key)
              next object if @first
              raise ConflictError, "primary data holds #{key.join(':')} twice" unless merge(@written[key], object)

              next nil
            end
            @written[key] = object
            @instances[key] = instance
            object
          end.compact
          instances.each { |instance| traverse(instance, @include) } unless @include.empty?
          objects
        end

        # @return [Array<Hash>] included resource objects, in traversal order
        attr_reader :included

        private

        def identity(instance)
          definition = JSONAPI.definition(instance.class, @casing)
          [definition.type, instance.public_send(definition.id)&.to_s]
        end

        def traverse(instance, tree)
          unless @first # its other representations may lead to other resources; the tree ends the walk
            visit = [identity(instance), tree.object_id]
            return if @visited.key?(visit)

            @visited[visit] = true
          end
          definition = JSONAPI.definition(instance.class, @casing)
          tree.each do |name, subtree|
            relationship = definition.relationship(name)
            value = instance.public_send(name)
            if Model::Unset.equal?(value) || (value.nil? && relationship.many)
              raise MissingIncludedData, "#{identity(instance).join(':')}: relationship #{name} was not loaded (nil) and cannot be included"
            end

            (relationship.many ? value : [value]).each do |related|
              next if related.nil?

              written = include_related(related, name)
              traverse(written, subtree) unless subtree.empty?
            end
          end
        end

        # @return [Object] the instance written for the related resource's identity
        def include_related(related, name)
          key = identity(related)
          return related if @first && @written.key?(key)

          object = resource(related)
          if @written.key?(key)
            unless merge(@written[key], object)
              raise ConflictError, "#{key.join(':')} is reached with two different representations (through #{name})"
            end

            return @instances[key]
          end

          @written[key] = object
          @instances[key] = related
          @included << object
          related
        end

        # Merges `other` into the written resource object `written`.
        # @return [Boolean] false when they conflict
        def merge(written, other) # rubocop:disable Naming/PredicateMethod -- merges; the result says whether it could
          return true if written == other
          return false unless written.except(:relationships) == other.except(:relationships)

          mine = written[:relationships] || {}
          theirs = other[:relationships] || {}
          added = {}
          theirs.each do |name, object|
            if mine.key?(name)
              next if mine[name] == object
              next if mine[name].key?(:data) && !object.key?(:data) && mine[name].except(:data) == object
              return false unless !mine[name].key?(:data) && object.key?(:data) && object.except(:data) == mine[name]
            end
            added[name] = object # linkage the written object lacks (not loaded there)
          end
          written[:relationships] = mine.merge(added) unless added.empty?
          true
        end

        def resource(instance)
          definition = JSONAPI.definition(instance.class, @casing)
          type = definition.type
          allowed = @fields && @fields[type]
          attributes = {}
          definition.writes.each do |write|
            next if allowed && !allowed.include?(write.key)

            value = instance.public_send(write.name)
            next if Model::Unset.equal?(value)

            attributes[write.member] = if write.plain then value
                                       elsif @casing then Model::Casing.dump(write.type, value, @casing)
                                       else Model::Shared::Wire.value(write.type, value)
                                       end
          end
          relationships = {}
          definition.relationships.each do |relationship|
            next if allowed && !allowed.include?(relationship.key)

            object = relationship_object(instance, relationship)
            relationships[relationship.member] = object if object
          end

          out = { type: type, id: instance.public_send(definition.id)&.to_s }
          out[:attributes] = attributes unless attributes.empty?
          out[:relationships] = relationships unless relationships.empty?
          supplier = @resource_meta[type]
          if definition.meta
            out[:meta] = Writer.declared_meta(definition.meta, call(supplier, instance), "#{type} meta")
          elsif supplier
            raise Error, "#{type} meta was given, but #{instance.class.name || instance.class.inspect} declares none (Resource[..., meta: Model])"
          end
          out
        end

        # The relationship object: its linkage. A to-many relationship that was not loaded (nil)
        # has none, so it is omitted.
        def relationship_object(instance, relationship)
          value = instance.public_send(relationship.name)
          value = nil if (unset = Model::Unset.equal?(value))
          out = {}
          if relationship.many
            out[:data] = value.map { |related| identifier(related) } unless value.nil?
          elsif !unset
            out[:data] = value && identifier(value)
          end
          out.empty? ? nil : out
        end

        def identifier(instance)
          type, id = identity(instance)
          { type: type, id: id }
        end

        def call(callable, instance) = callable&.call(instance)
      end
    end
  end
end
