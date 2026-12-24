# frozen_string_literal: true

module Adornment
  module API
    # An error format: how an {HTTPError} becomes a Rack response, and what the OpenAPI document
    # says of that response. A format is a subclass with two methods:
    #
    # - `body(error, context)`: what one error answers with, as plain data;
    # - `schema(error_class, fields)`: the JSON Schema of that answer, for one error class.
    #
    #     class ApiErrors < Adornment::API::ErrorRenderer
    #       def body(error, _context)
    #         { error: error.code, message: error.detail, data: fields(error) }
    #       end
    #
    #       def schema(error_class, fields)
    #         { type: "object",
    #           properties: { error: { const: error_class.code }, message: { type: "string" }, data: fields || { type: "object" } },
    #           required: %w[error message data] }
    #       end
    #     end
    #
    #     class ShopApp < Adornment::API::App[error_renderer: ApiErrors.new]
    #
    # The class does the rest. On the wire: the error's status and headers, the content type, the
    # JSON text (a byte that is not text or a number that is not finite never breaks it,
    # {Runtime::Renderers.json}) and the 500 answered when rendering fails, which has the format's
    # body too. In the document: one component per error class (`Error_<code>`), and `anyOf` for
    # the errors that share a status. The errors' own fields follow the app's casing on both sides
    # ({#fields} and the `fields` given to `schema`).
    #
    # A format may also change `content_type`, ask for the context of an error (`needs_context?`,
    # to show where in the request it is) and describe what its body has around the error
    # (`envelope`). {Runtime::Renderers::Default} and {Runtime::Renderers::JSONAPI} are such
    # subclasses.
    #
    # A renderer is frozen once built. A subclass with settings of its own sets them before `super`:
    #
    #     def initialize(docs:, **)
    #       @docs = docs
    #       super(**)
    #     end
    class ErrorRenderer
      NO_FIELDS = {}.freeze
      private_constant :NO_FIELDS

      # @return [Symbol, nil] the casing of the errors' own fields ({Casing}); nil: as declared
      attr_reader :casing

      # @param casing [Symbol, nil] the casing of the errors' own fields; an app gives its own
      #   ({#with_casing}), so a renderer is built without one
      # @raise [NotImplementedError] when the subclass has no `body`
      def initialize(casing: nil)
        apply_casing(casing)
      end

      # @param casing [Symbol, nil]
      # @return [ErrorRenderer] this renderer writing the errors' own fields in `casing`: itself,
      #   or a copy that keeps the subclass's settings
      # @raise [TypeError] when the subclass's `initialize` did not call `super`
      def with_casing(casing)
        raise TypeError, "#{self.class}#initialize does not call super: the renderer is not built" unless frozen?

        casing == @casing ? self : dup.apply_casing(casing)
      end

      # @return [String] the media type of every body, the 500's included
      def content_type = JSON_TYPE

      # Whether `body` reads the context of this error ({Runtime::ErrorContext}: where the inputs
      # of the request are). One is built only for the errors that need it.
      # @param _error [HTTPError]
      # @return [Boolean]
      def needs_context?(_error) = false

      # @param error [HTTPError]
      # @param headers [Headers] the error's headers, checked against the ones its class declares
      # @param context [Runtime::ErrorContext, nil] nil unless {#needs_context?} asked for it
      # @return [Array] a Rack response
      def render(error, headers, context = nil)
        headers["content-type"] = content_type
        [error.status, headers, [Runtime::Renderers.json(body(error, context))]]
      end

      # The 500 answered when rendering fails or a response is refused. Its body is written when
      # the renderer is built, so answering it cannot fail.
      # @return [Array] a Rack response
      def fallback = [500, { "content-type" => content_type }, @fallback]

      # Adds the schema of one error class to the document, as the component `Error_<code>` (a
      # second schema with the same code is `Error_<code>_2`). A model class given as the schema
      # is its own component.
      # @param error_class [Class] an {HTTPError} class
      # @param components [OpenAPI::Components]
      # @return [Hash] a `$ref` to it
      # @raise [TypeError] when `schema` returns neither a Hash nor a model class
      def openapi_ref(error_class, components)
        described = schema(error_class, fields_schema(error_class, components))
        return components.model_ref(described, :output) if Model.model?(described)

        said = "#{self.class}#schema(#{error_class.name || error_class.inspect}, fields)"
        raise TypeError, "#{said} returns a JSON Schema (a Hash) or a model class, got #{described.inspect}" unless described.is_a?(::Hash)

        written = documented(described) do |found|
          raise TypeError, "#{said} holds #{found.inspect}, which is not a model class" unless Model.model?(found)

          components.model_ref(found, :output)
        end
        components.add("Error_#{error_class.code}", written)
      end

      # The schema of a response body, from the schemas of the errors one status answers with
      # (what {#openapi_ref} returned): the one schema, or `anyOf` of several, in the format's
      # `envelope`.
      # @param refs [Array<Hash>]
      # @return [Hash]
      # @raise [TypeError] when the envelope holds a class
      def openapi_body(refs)
        documented(envelope(OpenAPI.any_of(refs))) do |found|
          raise TypeError, "#{self.class}#envelope holds #{found.inspect}: a model class goes in schema(error_class, fields)"
        end
      end

      protected

      # Sets what depends on the casing, and freezes the renderer.
      # @return [self]
      def apply_casing(casing)
        @casing = casing
        @fallback = [Runtime::Renderers.json(fallback_body).freeze].freeze
        freeze
      end

      private

      # What one error answers with: the whole body, as a Hash of plain data (what `JSON.generate`
      # writes; a Time or a Date is written as ISO 8601). Build it from the error as it is, not
      # through a model: an error repeats what a request sent (a name with a byte that is not
      # text), which a model may refuse, and a format that raises answers the 500.
      # @param _error [HTTPError]
      # @param _context [Runtime::ErrorContext, nil] nil unless {#needs_context?} asked for it,
      #   and for the 500 of {#fallback}
      # @return [Hash]
      def body(_error, _context) = raise(NotImplementedError, "#{self.class} has no body(error, context): what one error answers with")

      # The JSON Schema of what `body` writes for one error of this class: a Hash (its names may
      # be Symbols), or a model class that describes it. A model class anywhere inside the Hash
      # stands for a reference to that model's schema. A model is documented with the names it
      # declares, whatever the casing of the app: the body is the format's to write, and only
      # `fields` follow the casing.
      # @param error_class [Class] an {HTTPError} class
      # @param _fields [Hash, nil] the JSON Schema of the class's own fields, an object schema in
      #   the app's casing; nil when it declares none, and for a validation error
      # @return [Hash, Class]
      def schema(error_class, _fields)
        raise NotImplementedError, "#{self.class} has no schema(error_class, fields): the JSON Schema of what body writes for #{error_class}"
      end

      # The JSON Schema of a whole body, around the schema of its error. A format whose body is
      # the error leaves it; one that wraps the error (in a list, under a key) describes that:
      #
      #     def envelope(error) = { type: "object", properties: { errors: { type: "array", items: error } } }
      #
      # @param error [Hash] the schema of an error the status answers with (`anyOf` of several)
      # @return [Hash]
      def envelope(error) = error

      # @param error [HTTPError]
      # @return [Hash{Symbol => Object}] the error's own fields, named in the app's casing; none
      #   for a validation error, whose failed inputs are `error.details`
      def fields(error) = error.is_a?(RequestValidationError) ? NO_FIELDS : Runtime::Renderers.meta(error, @casing)

      # The body of {#fallback}: what this format writes for a plain {InternalError}. A subclass
      # overrides it to answer with something else.
      # @return [Hash]
      def fallback_body = body(InternalError.new, nil)

      # The `fields` given to `schema`.
      def fields_schema(error_class, components)
        return nil if error_class <= RequestValidationError || error_class.schema[:fields].empty?

        components.model_generator(@casing).object(error_class, :output)
      end

      # A schema as the document takes it: every name a String (the document is written as JSON,
      # where a name given both as a Symbol and as a String would be there twice), and what the
      # block gives for a class (a `$ref` to a model's schema).
      def documented(schema, &model)
        case schema
        when ::Hash then schema.to_h { |key, value| [key.to_s, documented(value, &model)] }
        when ::Array then schema.map { |value| documented(value, &model) }
        when ::Module then model.call(schema)
        else schema
        end
      end
    end
  end
end
