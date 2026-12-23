# frozen_string_literal: true

module Adornment
  module API
    # An uploaded file, passed to `Upload` parameters. Reads advance from the current
    # position: calling `read(1024)` twice reads two consecutive chunks.
    class UploadFile
      # @return [String, nil]
      attr_reader :filename
      # @return [String, nil] the part's Content-Type
      attr_reader :content_type
      # @return [String, nil] the part's raw headers
      attr_reader :headers
      # @return [IO] the temporary file holding the content
      attr_reader :io

      # @api private
      # @param part [Hash] a Rack multipart part (`:filename`, `:type`, `:head`, `:tempfile`)
      def self.from(part)
        part[:tempfile].rewind
        new(filename: part[:filename], content_type: part[:type], headers: part[:head], io: part[:tempfile])
      end

      def initialize(filename:, content_type:, headers:, io:)
        @filename = filename
        @content_type = content_type
        @headers = headers
        @io = io
      end

      # @return [Integer] bytes
      def size = @io.size

      # Reads from the current position: everything left, or up to `length` bytes.
      # @return [String, nil] nil at the end of the file when `length` is given
      def read(length = nil) = @io.read(length)

      # Moves to byte `offset` from the start.
      # @return [0]
      def seek(offset) = @io.seek(offset)

      # Moves to the start.
      # @return [0]
      def rewind = @io.rewind

      def inspect = "#<Adornment::API::UploadFile #{@filename.inspect} #{@content_type} #{size} bytes>"
    end

    # The parameter annotations (markers), declared for the next method with one `Params`:
    #
    #   Get "/items/{id}"
    #   Params id: Path[Integer],
    #          page: Query[Integer, default: 1],
    #          trace: Header[Optional[String], alias: "X-Trace-ID", default: nil],
    #          items: Dep[ItemRepository],
    #          request: Request
    #   def show(id:, page:, trace:, items:, request:) = ...
    #
    # Brackets build frozen metadata objects; `Request`, `Response`, `SecurityScopes` and `Upload`
    # may be written bare. `Query[Integer]` declares a query parameter that must convert
    # to an integer before it is passed to the method.
    #
    # The module holds the marker constants (`Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`,
    # `Upload`, `Request`, `Response`, `Dep`, `Security`, `SecurityScopes`), {UploadFile},
    # and the types ({Boolean}, {Optional}, {List}, {Any}). Endpoint classes see them through {Endpoint}, dependency classes
    # through {Deps}; any module may include it for the constants alone. Nothing is defined at the
    # top level.
    module Parameters
    end

    # Shared value rules of the markers and of `Params`: plain functions, called explicitly by each
    # marker's initializer and by the compiler.
    # @api private
    module Rules
      ABSENT = Marker::ABSENT
      # Kind => the source its wire names share (form fields and uploads are one form).
      SOURCES = { path: :path, query: :query, header: :header, cookie: :cookie, form: :form, upload: :form, body: :body }.freeze
      FLATTENED = %i[query header cookie form].freeze
      # The parameter kinds `Params` and the compiler support ({Marker} `parameter_kind`).
      KINDS = %i[path query header cookie body form upload request response dep security_scopes].freeze
      NUMBER = [Integer, Float].freeze
      # The scalar parameter types, validated by adornment-model ({Caster}); Time and Date read
      # their `format:` (ISO 8601 by default).
      SCALARS = [String, Integer, Float, Boolean, Time, Date, Any].freeze
      class << self
        # @return [Boolean] whether an option was written (not left at ABSENT)
        def given?(value) = !value.equal?(ABSENT)

        # Raises with `reason` when an option the marker does not take was written.
        def reject!(label, option, value, reason)
          raise ArgumentError, "#{label} does not take #{option}: (#{reason})" if given?(value)
        end

        # A default is copied and deep-frozen once, when declared, and shared by every request. A
        # factory (a Proc) cannot be copied: it is made shareable itself, so it must be written
        # where `self` is shareable (a class or module body) and capture no mutable local variables.
        # @return [Object] a Ractor-shareable copy, or the shareable factory (ABSENT stays ABSENT)
        # @raise [ArgumentError] for values that cannot be made shareable
        def shareable(label, value)
          return value unless given?(value)
          return Ractor.make_shareable(value) if value.is_a?(Proc)

          Ractor.make_shareable(value, copy: true)
        rescue StandardError => e
          made = value.is_a?(Proc) ? "made" : "copied into"
          raise ArgumentError, "#{label} default: #{value.inspect} cannot be #{made} a frozen, shareable value " \
                               "(#{e.class}: #{e.message}); #{unshareable_hint(value)}"
        end

        def unshareable_hint(value)
          return "use plain data" unless value.is_a?(Proc)

          receiver = begin
            value.binding.receiver
          rescue ArgumentError # a Proc made from a method or a Symbol has no binding
            nil
          end
          if receiver.nil? || Ractor.shareable?(receiver)
            "a factory may only refer to shareable values"
          else
            "write the factory in a class or module body: its self (#{receiver.inspect}) cannot be shared"
          end
        end

        def boolean(problems, option, value)
          return if !given?(value) || value == true || value == false

          problems << "#{option}: must be true or false, got #{value.inspect}"
        end

        def alias_name(problems, value)
          return if !given?(value) || (value.is_a?(String) && !value.empty?)

          problems << "alias: must be a non-empty String, got #{value.inspect}"
        end

        # Documentation options accepted by every value marker.
        def documentation(problems, title:, description:, examples:, deprecated:, include_in_schema:, json_schema_extra:)
          boolean(problems, :deprecated, deprecated)
          boolean(problems, :include_in_schema, include_in_schema)
          problems << "title: must be a String, got #{title.inspect}" if given?(title) && !title.is_a?(String)
          problems << "description: must be a String, got #{description.inspect}" if given?(description) && !description.is_a?(String)
          if given?(examples) && !examples.is_a?(Array) then problems << "examples: must be an Array, got #{examples.inspect}"
          elsif given?(examples) && !Model::JSONSchema.json_value?(examples)
            problems << "examples: must hold JSON values (plain data: the document is written from them), got #{examples.inspect}"
          end
          return unless given?(json_schema_extra)

          if !(json_schema_extra.is_a?(Hash) && json_schema_extra.keys.all? { |k| k.is_a?(Symbol) || k.is_a?(String) })
            problems << "json_schema_extra: must be a Hash with Symbol or String keys, got #{json_schema_extra.inspect}"
          elsif !Model::JSONSchema.json_value?(json_schema_extra)
            problems << "json_schema_extra: must hold JSON values (plain data: the document is written from them), got #{json_schema_extra.inspect}"
          end
        end

        # A dependency target and its scopes (`Dep`, `Security`).
        def dependency(problems, short, target, scopes)
          unless target.is_a?(Class) || target.is_a?(Security::Scheme)
            problems << "#{short} takes a class or a security scheme, got #{target.inspect}" \
                        "#{"; symbol keys are not supported: write #{short}[SomeClass]" if target.is_a?(Symbol)}"
          end
          return if !given?(scopes) || (scopes.is_a?(Array) && scopes.all?(String))

          problems << "scopes: must be an Array of Strings, got #{scopes.inspect}"
        end

        # @raise [ArgumentError] with every problem, prefixed by the marker's label
        def raise_problems!(label, problems)
          raise ArgumentError, "#{label} #{problems.join('; ')}" unless problems.empty?
        end

        # @return [Boolean] whether `type` is a scalar parameter type
        def scalar?(type) = SCALARS.include?(type)

        # @return [Boolean] whether `type` is `Optional[T]`
        def optional?(type) = type.is_a?(Model::Optional::Type)

        # @return [Object] T of `Optional[T]`, else `type`
        def unwrap(type) = optional?(type) ? type.item : type

        # @return [Boolean] whether `type` is `List[T]`
        def list?(type) = type.is_a?(Model::List::Type)

        # @return [Boolean] whether `type` is `List[UploadFile]`
        def upload_list?(type) = list?(type) && type.item == UploadFile && type.extra.empty? && type.options.empty?

        # @return [Symbol, nil] :number, :string or :list for those types (else nil)
        def category(type)
          type = unwrap(type)
          return :number if NUMBER.include?(type)
          return :string if type == String

          :list if list?(type)
        end

        # @return [String] a parameter's wire name: `alias:`, else the keyword (headers: `_` => `-`)
        def wire(kind, name, alias_name)
          return alias_name if alias_name
          return name.tr("_", "-") if kind == :header

          name
        end

        # @return [String] the key a wire name is looked up and compared by (headers: Rack's env key)
        def lookup(kind, wire) = kind == :header ? Runtime::Sources.header_key(wire) : wire

        # @return [Symbol, nil] the kind of an adornment-api parameter, nil for anything else (an
        #   object that is not a {Marker} or {Parameter}, or one whose `parameter_kind` is
        #   not supported)
        def kind(annotation)
          return nil unless annotation.is_a?(Marker) || annotation.is_a?(Parameter)

          kind = annotation.parameter_kind
          KINDS.include?(kind) ? kind : nil
        end
      end
    end

    # `Security[OAUTH2]`, `Security[CurrentUser, scopes: ["items:read"]]`: a dependency with
    # scopes. Also the namespace of the security schemes (security.rb reopens it).
    class Security
      include Marker

      def self.parameter_kind = :dep

      ARGUMENTS = %i[type].freeze
      OPTIONS = %i[scopes cache].freeze
      attr_reader(*ARGUMENTS, *OPTIONS)

      def initialize(type, scopes: ABSENT, cache: ABSENT, default: ABSENT)
        Rules.reject!("Security[...]", :default, default, "a dependency is always resolved")
        problems = []
        Rules.boolean(problems, :cache, cache)
        Rules.dependency(problems, "Security", type, scopes)
        Rules.raise_problems!("Security[...]", problems)

        @type = type
        @scopes = scopes
        @cache = cache
      end
    end

    # A value parameter (`Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`): an adornment-model
    # {Adornment::Model::Field} (the type, `default:` and the constraints, checked by the model
    # as for any field) plus where it is read from and how OpenAPI documents it. `Params` holds
    # these built Fields, and the app compiles each one as it is ({Adornment::Model::TypeAdapter}),
    # so a parameter and a model field are one thing:
    #
    #   Query[Integer, default: 1, ge: 1]
    #   Query[List[String, min_length: 1], max_items: 5, default: []]
    #   Header[Optional[String], pattern: /\A\w+\z/, alias: "X-Trace-ID", default: nil]
    #
    # A problem with the type, the default or a constraint raises {Adornment::Model::DefinitionError}
    # naming the declaration's line; a problem with the other options raises ArgumentError.
    class Parameter < Model::Field
      # The options every value parameter takes besides the Field's.
      DOCUMENTATION = %i[title description examples deprecated include_in_schema json_schema_extra].freeze
      OPTIONS = [:alias, *DOCUMENTATION].freeze

      # Parameters live in `Params`, never above a reader.
      def self.attaches? = false

      # Errors name the line of `Query[...]`, not this file's frames.
      def self.own_frames = OWN_FRAMES

      # The model's frames and this file's (the construction of a parameter).
      OWN_FRAMES = Regexp.union(Model::Field::OWN_FRAMES, /\A#{Regexp.escape(__FILE__)}\z/)

      # `Query[Integer, default: 1]`: the same as `new`.
      def self.[](...) = new(...)

      # @return [String] the last segment of the constant name (`Query`)
      def self.short_name = name ? name.split("::").last : inspect

      attr_reader(*OPTIONS)

      # @param type [Object] the parameter's type, as `Field` takes it
      # @param options [Hash] `default:`, the constraints (both as `Field` takes them), and {OPTIONS}
      def initialize(type, **options)
        own = options.slice(*self.class::OPTIONS)
        super(type, **options.except(*self.class::OPTIONS))
        label = "#{self.class.short_name}[...]"
        # Shared by every request (a factory: called for each one), so Ractor-shareable.
        @default = Rules.shareable(label, @default) if default?
        problems = []
        check(problems, own)
        Rules.raise_problems!(label, problems)
        own.each { |option, value| instance_variable_set(:"@#{option}", value) }
      end

      # @return [Symbol] the parameter kind (its class's `parameter_kind`)
      def parameter_kind = self.class.parameter_kind

      # @param field [Symbol]
      # @return [Boolean] whether the option was given (an explicit nil or false counts)
      def provided?(field) = field == :default ? default? : instance_variable_defined?(:"@#{field}")

      # @return [Hash{Symbol => Object}] the given options other than the type's constraints:
      #   `default:` and {OPTIONS}, in declaration order (frozen)
      def options
        out = {}
        out[:default] = default if default?
        self.class::OPTIONS.each { |option| out[option] = instance_variable_get(:"@#{option}") if provided?(option) }
        out.freeze
      end

      # @return [String] as written: `Query[Integer, default: 1, ge: 1]`
      def inspect
        rendered = [type.inspect, *options.merge(constraints).map { |key, value| "#{key}: #{value.inspect}" }]
        "#{self.class.short_name}[#{rendered.join(', ')}]"
      end
      alias to_s inspect

      private

      def check(problems, own)
        Rules.alias_name(problems, own.fetch(:alias, Marker::ABSENT))
        Rules.documentation(problems, **DOCUMENTATION.to_h { |option| [option, own.fetch(option, Marker::ABSENT)] })
      end
    end

    module Parameters
      # `Path[Integer, gt: 0]`: a path parameter, always required.
      class Path < Parameter
        def self.parameter_kind = :path

        OPTIONS = DOCUMENTATION

        def initialize(type, **options)
          Rules.reject!("Path[...]", :default, options.fetch(:default, Marker::ABSENT),
                        "path parameters are always required, whatever the Ruby keyword's default")
          Rules.reject!("Path[...]", :alias, options.fetch(:alias, Marker::ABSENT), "the name must match the route template")
          raise ArgumentError, "Path[...] Path takes a scalar type, not #{type.inspect}" if Rules.optional?(type)

          super
        end
      end

      # `Query[Integer, default: 1, alias: "p"]`: a query parameter (a model type: flattened fields).
      # `Query[Filters, casing: :kebab]` names a query model's fields (and its nested models') in a
      # casing ({Casing}); query names never follow `App[casing:]`.
      class Query < Parameter
        def self.parameter_kind = :query

        OPTIONS = [:alias, :casing, *DOCUMENTATION].freeze
        # @return [Symbol, nil] `casing:`, the casing of a query model's names ({Casing}); nil: declared
        attr_reader :casing

        private

        def check(problems, own)
          casing = own.fetch(:casing, Marker::ABSENT)
          problems << "casing: #{Casing.problem(casing)}" if Rules.given?(casing) && Casing.problem(casing)
          super
        end
      end

      # `Header[String, alias: "X-Trace-ID"]`: a header (`_` reads as `-` without an alias).
      class Header < Parameter
        def self.parameter_kind = :header
      end

      # `Cookie[String]`: a cookie.
      class Cookie < Parameter
        def self.parameter_kind = :cookie
      end

      # `Body[ItemIn, embed: true]`: the request body (or one key of it). `Body[JSONAPI[ArticleInput]]`:
      # a JSON:API document, read into the resource class ({JSONAPI::RequestAdapter}).
      class Body < Parameter
        def self.parameter_kind = :body

        OPTIONS = [:alias, :embed, :casing, *DOCUMENTATION].freeze
        attr_reader :embed
        # @return [Symbol, nil] `casing:`, the casing of the body ({Casing}); nil: the app's
        attr_reader :casing

        # @return [JSONAPI::Document, nil] the document the body is; `type` is then its resource class
        attr_reader :document

        def initialize(type, **)
          document = Rules.unwrap(type)
          unless document.is_a?(JSONAPI::Document)
            super
            return
          end

          unless JSONAPI.resource(document.schema)
            raise ArgumentError, "Body[...] a request document holds one resource (a model class that includes " \
                                 "Adornment::API::JSONAPI::Resource[type: ...]), got #{document.inspect}"
          end
          raise ArgumentError, "Body[#{document.inspect}]: meta: declares a response's meta; a request document's is not read" if document.meta

          super(Rules.optional?(type) ? Model::Optional[document.schema] : document.schema, **)
          @document = document
        end

        # @return [String] as written: `Body[JSONAPI[ArticleInput]]`
        def inspect = document ? super.sub(document.schema.inspect) { document.inspect } : super
        alias to_s inspect

        private

        def check(problems, own)
          Rules.boolean(problems, :embed, own.fetch(:embed, Marker::ABSENT))
          casing = own.fetch(:casing, Marker::ABSENT)
          problems << "casing: #{Casing.problem(casing)}" if Rules.given?(casing) && Casing.problem(casing)
          super
        end
      end

      # `Form[String]`: a form field.
      class Form < Parameter
        def self.parameter_kind = :form
      end

      # `Upload`, `Upload[List[UploadFile]]`: uploaded files (the type defaults to {UploadFile}).
      class Upload
        include Marker

        def self.parameter_kind = :upload

        ARGUMENTS = %i[type].freeze
        OPTIONS = %i[default alias title description examples deprecated include_in_schema
                     json_schema_extra].freeze
        attr_reader(*ARGUMENTS, *OPTIONS)

        def initialize(type = UploadFile, default: ABSENT, alias: ABSENT,
                       title: ABSENT, description: ABSENT, examples: ABSENT,
                       deprecated: ABSENT, include_in_schema: ABSENT, json_schema_extra: ABSENT)
          alias_name = binding.local_variable_get(:alias)
          # Single uploads take only `default: nil`; lists `default: nil` or `default: []`. Never files.
          if Rules.given?(default) && !(Rules.list?(type) ? [nil, []] : [nil]).include?(default)
            raise ArgumentError, "Upload[...] default: must be #{Rules.list?(type) ? 'nil or []' : 'nil'} " \
                                 "(an upload default is never a file), got #{default.inspect}"
          end
          default = Rules.shareable("Upload[...]", default)
          problems = []
          Rules.alias_name(problems, alias_name)
          Rules.documentation(problems, title: title, description: description, examples: examples, deprecated: deprecated,
                                        include_in_schema: include_in_schema, json_schema_extra: json_schema_extra)
          unless type == UploadFile || Rules.upload_list?(type)
            problems << "Upload takes UploadFile or List[UploadFile] (or nothing), got #{type.inspect}"
          end
          Rules.raise_problems!("Upload[...]", problems)

          @type = type
          @default = default
          @alias = alias_name
          @title = title
          @description = description
          @examples = examples
          @deprecated = deprecated
          @include_in_schema = include_in_schema
          @json_schema_extra = json_schema_extra
        end
      end

      # `Request`: the Rack request, injected.
      class Request
        include Marker

        def self.parameter_kind = :request

        ARGUMENTS = %i[].freeze
        OPTIONS = %i[].freeze

        def initialize(default: ABSENT)
          Rules.reject!("Request[...]", :default, default, "the request is injected, never absent")
        end
      end

      # `Response`: the response being built, injected.
      class Response
        include Marker

        def self.parameter_kind = :response

        ARGUMENTS = %i[].freeze
        OPTIONS = %i[].freeze

        def initialize(default: ABSENT)
          Rules.reject!("Response[...]", :default, default, "the response is injected, never absent")
        end
      end

      # `Dep[ItemRepository, cache: false]`: a dependency, built per request (cached by default).
      class Dep
        include Marker

        def self.parameter_kind = :dep

        ARGUMENTS = %i[type].freeze
        OPTIONS = %i[cache].freeze
        attr_reader(*ARGUMENTS, *OPTIONS)

        def initialize(type, cache: ABSENT, default: ABSENT)
          Rules.reject!("Dep[...]", :default, default, "a dependency is always resolved")
          problems = []
          Rules.boolean(problems, :cache, cache)
          Rules.dependency(problems, "Dep", type, ABSENT)
          Rules.raise_problems!("Dep[...]", problems)

          @type = type
          @cache = cache
        end
      end

      # `SecurityScopes`: the scopes the `Security[...]` declarations above require, injected.
      class SecurityScopes
        include Marker

        def self.parameter_kind = :security_scopes

        ARGUMENTS = %i[].freeze
        OPTIONS = %i[].freeze

        def initialize(default: ABSENT)
          Rules.reject!("SecurityScopes[...]", :default, default, "the scopes are injected, never absent")
        end
      end

      Security = API::Security
      UploadFile = API::UploadFile
      Boolean = API::Boolean
      Optional = API::Optional
      List = API::List
      Any = API::Any
    end

    # `Params id: Path[Integer], page: Query[Integer, default: 1]`: the parameter declaration of the
    # next method, an ordinary adornment-core method annotation whose one field, `parameters`, is a
    # frozen Hash of keyword name => marker. It describes every keyword parameter of the method.
    #
    #   Params id: Path[Integer], page: Query[Integer, default: 1]
    #   def show(id:, page:) = ...
    #
    # Not repeatable: a second `Params` for one method raises `Adornment::DuplicateAnnotation`.
    # Building it normalizes bare markers with `new` and checks the mapping itself (every value a
    # marker, Body not combined with Form/Upload, unique wire names per source, flattened model
    # fields when the model's adapter is already registered); attaching it checks the method's
    # signature ({#validate}). Route templates, dependencies and the whole operation are checked
    # when the app is built.
    class Params
      include Adornment::Annotation[]

      attr_reader :parameters

      # `Params name: Marker, ...`: the mapping is the keywords.
      def initialize(**parameters)
        normalized = parameters.to_h do |name, value|
          [name, value.is_a?(Class) && (value < Marker || value < Parameter) ? Params.bare(name, value) : value]
        end
        Params.check!(normalized)
        @parameters = normalized
      end

      # @param name [Symbol]
      # @return [Marker, nil] the marker of one keyword
      def [](name) = parameters[name]

      # @return [Array<Symbol>] the declared keyword names, in declaration order
      def names = parameters.keys

      # Attachment-time check against the method's signature (adornment-core wraps the error in
      # `Adornment::DefinitionError`, its cause). An unannotated redefinition keeps the old
      # annotations without this check; the app build re-checks it.
      # @raise [SignatureError]
      def validate(site)
        problems = Signatures.problems(site.method.parameters, self)
        raise SignatureError, problems.join("; ") unless problems.empty?
      end

      # @return [String] `Params(id: Path[Integer])`
      def inspect = "Params(#{parameters.map { |name, marker| "#{name}: #{marker.inspect}" }.join(', ')})"
      alias to_s inspect

      class << self
        # @api private
        def bare(name, type)
          type.new
        rescue ArgumentError => e
          raise ArgumentError, "Params #{name}: bare #{type.short_name} needs arguments, write #{type.short_name}[...] (#{e.message})"
        end

        # @api private
        # @raise [ArgumentError]
        def check!(parameters)
          problems = []
          kinds = {}
          parameters.each do |name, annotation|
            kind = Rules.kind(annotation)
            if kind
              kinds[name] = kind
            elsif annotation.is_a?(Marker) || annotation.is_a?(Parameter)
              problems << "#{name}: #{annotation.inspect} has an unsupported parameter kind #{annotation.parameter_kind.inspect} " \
                          "(supported: #{Rules::KINDS.join(', ')})"
            else
              problems << "#{name}: #{annotation.inspect} is not an adornment-api parameter annotation"
            end
          end
          bodies = kinds.select { |_, kind| kind == :body }.keys
          if bodies.any? && kinds.values.intersect?(%i[form upload])
            problems << "Body and Form/Upload parameters cannot be combined (a request has one body)"
          end
          embedded = bodies.size > 1 || bodies.any? { |name| parameters[name].options[:embed] }
          names = Hash.new { |h, k| h[k] = [] }
          kinds.each do |name, kind|
            annotation = parameters[name]
            next if kind == :body && !embedded

            source = Rules::SOURCES[kind] or next
            fields = Rules::FLATTENED.include?(kind) ? model_fields(annotation.type) : nil
            if fields
              fields.each { |field| names[[source, Rules.lookup(kind, Rules.wire(kind, field, nil))]] << "#{name}: (field #{field})" }
            else
              names[[source, Rules.lookup(kind, Rules.wire(kind, name.to_s, annotation.options[:alias]))]] << "#{name}:"
            end
          end
          names.each do |(source, key), users|
            next if users.size < 2

            problems << "#{users.join(', ')} all read #{source == :body ? 'the body key' : "the #{source} name"} #{key.inspect}"
          end
          raise ArgumentError, "Params: #{problems.join('; ')}" unless problems.empty?
        end

        private

        # @return [Array<String>, nil] a flattened model's field names
        def model_fields(type)
          return nil unless Model.model?(type)

          Schema.build(type).model_fields.map(&:first)
        rescue StandardError
          nil
        end
      end
    end
  end
end
