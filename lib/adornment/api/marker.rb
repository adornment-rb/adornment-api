# frozen_string_literal: true

module Adornment
  module API
    # The shared behavior of the parameter markers (`Path`, `Query`, `Body`, ...): immutable value
    # objects built with brackets (`Query[Integer, default: 1]`, the same as `Query.new`).
    #
    # A marker class includes this module and declares its fields explicitly: `ARGUMENTS` (the
    # fields its initializer takes positionally, in order) and `OPTIONS` (the keywords it stores,
    # in order). Its own initializer checks the values and assigns every declared field; an
    # option the caller omitted keeps its default, {ABSENT}. `new` then removes the absent
    # options, copies and deep-freezes the other fields ({Adornment.immutable_copy}: the caller's
    # objects are never frozen) and freezes the marker, so `provided?` and {#options} tell an
    # omitted option from an explicit `nil` or `false`.
    #
    # Each marker class answers `parameter_kind` (a Symbol of {Rules::KINDS}); `Params` and the
    # compiler read markers only through this protocol.
    # @api private
    module Marker
      # The default of an option that is absent unless supplied.
      ABSENT = Object.new
      def ABSENT.inspect = "Adornment::API::Marker::ABSENT"
      def ABSENT.to_s = inspect
      ABSENT.freeze

      def self.included(base)
        super
        base.extend(ClassMethods)
      end

      # Class-level construction of the markers.
      module ClassMethods
        # `Query[Integer, default: 1]`: the same as `new`.
        def [](...) = new(...)

        # The class's own initializer, then the freezing rule: absent options removed, every
        # other field copied and deep-frozen, the marker frozen.
        # @return [Marker] frozen
        def new(...)
          marker = super
          seal(marker, self::ARGUMENTS)
          seal(marker, self::OPTIONS)
          marker.freeze
        end

        # @return [String] the last segment of the constant name (`Query`)
        def short_name = name ? name.split("::").last : inspect

        private

        def seal(marker, fields)
          fields.each do |field|
            ivar = :"@#{field}"
            next unless marker.instance_variable_defined?(ivar)

            value = marker.instance_variable_get(ivar)
            if value.equal?(ABSENT)
              marker.remove_instance_variable(ivar)
            else
              copied = Adornment.immutable_copy(value)
              marker.instance_variable_set(ivar, copied) unless copied.equal?(value)
            end
          end
        end
      end

      # @return [Symbol] the marker's parameter kind (its class's `parameter_kind`)
      def parameter_kind = self.class.parameter_kind

      # @param field [Symbol]
      # @return [Boolean] whether the field was supplied (an explicit nil or false counts)
      def provided?(field) = instance_variable_defined?(:"@#{field}")

      # @return [Hash{Symbol => Object}] the supplied options, in declaration order (frozen)
      def options = pick(self.class::OPTIONS).to_h.freeze

      # Same class and the same supplied fields.
      def ==(other) = equal?(other) || (other.class == self.class && fields == other.fields)

      def eql?(other) = equal?(other) || (other.class == self.class && fields.eql?(other.fields))

      def hash = [self.class, fields].hash

      # @return [String] as written: `Query[Integer, default: 1]`
      def inspect
        rendered = [*pick(self.class::ARGUMENTS).map { |_, value| value.inspect },
                    *pick(self.class::OPTIONS).map { |key, value| "#{key}: #{value.inspect}" }]
        "#{self.class.short_name}[#{rendered.join(', ')}]"
      end
      alias to_s inspect

      protected

      # @return [Array<Array(Symbol, Object)>] every supplied field, arguments first
      def fields = pick(self.class::ARGUMENTS) + pick(self.class::OPTIONS)

      private

      def pick(names)
        out = []
        names.each do |name|
          ivar = :"@#{name}"
          out << [name, instance_variable_get(ivar)] if instance_variable_defined?(ivar)
        end
        out
      end
    end
  end
end
