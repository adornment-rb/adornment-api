# frozen_string_literal: true

module Adornment
  # The annotation types written above `def`: routes, operation metadata, outputs and raised errors.
  module API
    # `Output AnyOf[A, B]`: the body fits one of the schemas or more (the first that accepts it
    # writes it). adornment-model's `AnyOf`, so an output and a model field say it the same way.
    AnyOf = Model::AnyOf

    # `Output Redirect, status: 301`: the action returns the target URL, sent as `Location`.
    module Redirect
      def self.inspect = "Adornment::API::Redirect"
    end

    # The method annotations, written above `def`. They are adornment-core types: named classes
    # whose frozen values never change how a method runs. Ruby's own initializers take their
    # arguments: optional fields are keywords (`Output ItemOut, 201` is an error,
    # `Output ItemOut, status: 201` is not).

    # `Get "/items"`: a route for one HTTP method. Routes carry only the path.
    class Get
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Post "/items"`.
    class Post
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Put "/items/{id}"`.
    class Put
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Patch "/items/{id}"`.
    class Patch
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Delete "/items/{id}"`.
    class Delete
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Head "/items"`.
    class Head
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # `Options "/items"`.
    class Options
      include Adornment::Annotation[]

      attr_reader :path

      def initialize(path)
        @path = path
      end
    end

    # HTTP method => route annotation type.
    VERB_TYPES = {
      "GET" => Get,
      "POST" => Post,
      "PUT" => Put, "PATCH" => Patch,
      "DELETE" => Delete,
      "HEAD" => Head,
      "OPTIONS" => Options
    }.freeze

    # `route` symbol => HTTP method, for `Route %i[get post], "/path"`.
    ROUTE_METHODS = VERB_TYPES.keys.to_h { |verb| [verb.downcase.to_sym, verb] }.freeze

    # `Route %i[put patch], "/path"`: one path for several methods. Repeatable.
    class Route
      include Adornment::Annotation[repeatable: true]

      attr_reader :methods, :path

      # Checked when declared, so a typo fails at its line.
      def initialize(methods, path)
        list = Array(methods)
        unknown = list.reject { |m| ROUTE_METHODS.key?(m) }
        raise ArgumentError, "Route methods must be some of #{ROUTE_METHODS.keys.inspect}, got #{methods.inspect}" if list.empty? || !unknown.empty?

        @methods = list.uniq
        @path = path
      end
    end

    # `Operation summary:, description:, id:, tags:, deprecated:, hidden:, extra:, dependencies:`:
    # the OpenAPI metadata of an operation in one annotation. `hidden: true` leaves it out of the
    # document; `extra:` is merged into its operation object. Entries in `dependencies:`
    # are built before the action, but their values are not passed to it.
    class Operation
      include Adornment::Annotation[]

      attr_reader :summary, :description, :id, :tags, :deprecated, :hidden, :extra, :dependencies

      def initialize(summary: nil, description: nil, id: nil, tags: [], deprecated: false, hidden: false, extra: {},
                     dependencies: [])
        @summary = summary
        @description = description
        @id = id
        @tags = tags
        @deprecated = deprecated
        @hidden = hidden
        @extra = extra
        @dependencies = dependencies
      end
    end

    # `Output Schema, status: 200, headers: {}, type: nil, selection: false, description: nil`: one response of an
    # action. Repeatable, one per status; the first declares the default status. The schema is a
    # Model class (or another adapter's schema), `[Schema]`, `AnyOf[A, B]`, `nil` (no body), `File`
    # (with `type:`), `Redirect` or `JSONAPI[...]`.
    #
    # `description:` is the response's text in the document (default: the status's reason phrase).
    #
    # `casing: :camel` writes the body's model fields and map keys in a casing ({Casing}),
    # instead of the app's (`App[casing:]`); `casing: :declared` writes the declared names.
    #
    # `JSONAPI[ArticleResponse]` (or `JSONAPI[[ArticleResponse]]` for a collection) renders a
    # resource model as a JSON:API 1.0 document, `application/vnd.api+json` (see {JSONAPI}). With it,
    # `selection: true` reads the request's `include` and `fields[TYPE]` query parameters
    # (documented in OpenAPI, validated before the action runs).
    class Output
      include Adornment::Annotation[repeatable: true]

      attr_reader :schema, :status, :headers, :type, :selection, :casing, :description

      def initialize(schema, status: 200, headers: {}, type: nil, selection: false, casing: nil, description: nil)
        @schema = schema
        @status = status
        @headers = headers
        @type = type
        @selection = selection
        @casing = casing
        @description = description
      end
    end

    # `Raises NotFoundError` or `Raises [ErrorA, ErrorB]`: every {HTTPError} the action (or, above
    # `def initialize`, a dependency's constructor) may raise. Read it with {Raises.errors_of}.
    class Raises
      include Adornment::Annotation[]

      attr_reader :errors

      def initialize(errors)
        @errors = errors
      end

      # @return [Array<Class>] the errors of a `Raises` annotation (one class or an Array of them)
      def self.errors_of(annotation) = annotation ? Array(annotation.errors) : []
    end

    # The annotation types that make a method a route.
    ROUTE_TYPES = [*VERB_TYPES.values, Route].freeze

    # @return [Array<Class>] the classes that declare at least one route on their own methods,
    #   found through adornment-core's discovery (weakly held, in registration order). Subclasses
    #   that only inherit routes are not listed.
    def self.declared_endpoints
      ROUTE_TYPES.flat_map { |type| Adornment.annotated_with(type).keys }.uniq
    end
  end
end
