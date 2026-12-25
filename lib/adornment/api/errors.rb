# frozen_string_literal: true

module Adornment
  module API
    # Base class of the errors adornment-api raises itself.
    class Error < Adornment::Error; end

    # Raised by {App#initialize} with every problem found while building the app.
    class RegistryError < Error
      # @return [Array<String>] one line per problem
      attr_reader :problems

      # @param problems [Array<String>]
      def initialize(problems)
        @problems = problems.dup.freeze
        super("#{problems.size} problem(s) in the endpoint registry:\n#{problems.map { |p| "  - #{p}" }.join("\n")}")
      end
    end

    # One request validation error, kept structured until the app's error renderer renders it.
    #
    # @!attribute [r] type
    #   @return [String] e.g. "missing", "int_parsing"
    # @!attribute [r] loc
    #   @return [Array<String, Integer>] the source, then the name and path: `["query", "page"]`
    # @!attribute [r] msg
    #   @return [String]
    # @!attribute [r] input
    #   @return [Object] the raw input (not rendered by the default renderer)
    # @!attribute [r] ctx
    #   @return [Hash, nil] details of a failed constraint
    #
    # A frozen value (`==`, `hash`, `to_h`); a plain class rather than `Data`, because one is built
    # per error on the request path and `Data`'s keyword construction allocates several objects.
    # The input of an adornment-model error is read from the request input when asked for (most
    # renderers never show it).
    class ErrorDetail
      attr_reader :type, :loc, :msg, :ctx

      def initialize(type:, loc:, msg:, input: nil, ctx: nil)
        @type = type
        @loc = loc
        @msg = msg
        @input = input
        @ctx = ctx
        @error = nil
        freeze
      end

      # @api private
      # @param error [Adornment::Model::Error] one of a Failure's errors: its input is read on demand
      # @param loc [Array]
      # @return [ErrorDetail]
      def self.from_model(error, loc) = allocate.__send__(:from_model, error, loc)

      # @return [Object] the raw input (not rendered by the default renderer)
      def input = @error ? @error.input : @input

      # @return [Hash{Symbol => Object}]
      def to_h = { type: @type, loc: @loc, msg: @msg, input: input, ctx: @ctx }

      def ==(other) = other.instance_of?(ErrorDetail) && other.to_h == to_h
      alias eql? ==

      def hash = [ErrorDetail, @type, @loc, @msg, input, @ctx].hash

      def inspect = "#<Adornment::API::ErrorDetail #{to_h.compact.map { |k, v| "#{k}=#{v.inspect}" }.join(', ')}>"
      alias to_s inspect

      private

      def from_model(error, loc)
        @type = error.code.name
        @loc = loc
        @msg = error.message
        @input = nil
        @ctx = error.ctx
        @error = error
        freeze
      end
    end

    # The value an action returned (or an error it raised) does not match its declaration. Always
    # answered with a 500, never a 422.
    class ResponseValidationError < Error; end

    # Raised in strict mode when an `ExceptionHandler` returns an error it does not declare.
    class UndeclaredError < Error; end

    # Raised in strict mode when a response carries headers that `Output` does not declare.
    class UndeclaredHeaderError < Error; end

    # The class-level configuration of {HTTPError}s, kept out of the class so its constants never
    # reach error class bodies (constant lookup there searches every ancestor).
    # @api private
    module ErrorSettings
      NONE = [].freeze
      EMPTY = {}.freeze

      TEXT = -> (v) { "must be a non-empty String" unless v.is_a?(String) && !v.empty? }

      # Setting (a key of `HTTPError[...]`, a class method of the error) => how its value is
      # checked: the problem, or nil.
      RULES = {
        status: -> (v) { "must be an Integer in 100..599" unless v.is_a?(Integer) && (100..599).cover?(v) },
        headers: -> (v) { "must be a Hash of name => type" unless v.is_a?(Hash) },
        code: TEXT,
        title: TEXT,
        description: -> (v) { TEXT.call(v) unless v.nil? }
      }.freeze

      # The settings that belong to one class, not to its subclasses.
      OWN = %i[code description].freeze

      # Field names an error may not declare: its own members and `Exception`'s methods.
      RESERVED = %i[source detail headers meta status code title id links
                    message cause backtrace backtrace_locations full_message exception set_backtrace detailed_message].freeze

      # Keys a field may not be written under: the body has them (`{"code", "message", ...fields}`).
      RESERVED_KEYS = %i[code message].freeze

      # One `from` declaration: `exception` is answered with `error`, built from the block's Hash
      # (or, without a block, from the exception's readers named like the error's fields).
      Mapping = Data.define(:exception, :error, :block, :location)

      OBJECT_HASH = ::Kernel.instance_method(:hash)

      # What is wrong with the settings of an error class, which may define them itself.
      # @param klass [Class]
      # @return [Array<String>]
      def self.problems(klass)
        RULES.filter_map do |key, rule|
          value = klass.public_send(key)
          problem = rule.call(value)
          "#{klass}.#{key} #{problem}, got #{value.inspect}" if problem
        end
      end

      # The JSON Schema of the `code` or `title` in a body: the class's own, unless its errors
      # define theirs.
      # @return [Hash]
      def self.text_schema(klass, key)
        klass.instance_method(key).owner.equal?(HTTPError) ? { "const" => klass.public_send(key) } : { "type" => "string" }
      end

      # Why `from` and `ExceptionHandler` do not take `exception`: no app would ever ask its mapping.
      # A module is taken, since an exception may include it.
      # @param exception [Module]
      # @return [String, nil]
      def self.mapping_problem(exception)
        return nil unless exception.is_a?(Class)

        if exception <= HTTPError || exception <= ResponseValidationError
          "#{exception.inspect} is answered by the app itself, never through a mapping (App[error_renderer:] changes its format)"
        elsif Runtime::Reporter::UNHANDLED.none? { |kind| exception <= kind || kind <= exception }
          "#{exception.inspect} is not an exception an app answers (a StandardError, a ScriptError or a SystemStackError)"
        end
      end
    end

    # An error an action may raise, answered with its status and the app's error renderer. It is
    # also an adornment-model class: its fields (`Field(...)` above `attr_reader`) are validated
    # when it is built and rendered as its `meta`.
    #
    #   class OutOfStock < Adornment::API::HTTPError[status: 409, title: "Out of stock"]
    #     Field(String)
    #     attr_reader :sku
    #
    #     from Orders::OutOfStock        # answers the domain error: OutOfStock.new(sku: e.sku)
    #
    #     def detail = "#{sku} is out of stock"   # default: the title
    #   end
    #
    #   raise OutOfStock.new(sku: "A-1")
    #   raise OutOfStock.new(sku: "A-1").at(:order, :sku).with_detail("gone")
    #
    # The settings, in the brackets: `status:`, `headers:` (name => value type), `code:` (default:
    # the class name, snake_case, without "_error") and `title:` (default: the status's reason
    # phrase), and `description:`, the text of its response in the document. They are inherited, except
    # `code` and `description`, which belong to one class. Each is a method of the class, and all but the
    # description of the error too; either may be overridden: `def self.title = "Out of stock"` for the class,
    # `def title = "#{sku} is sold out"` for one error. Instances are not frozen (Ruby sets no backtrace on a
    # frozen exception), and compare by identity, as exceptions do. Error classes are cold code:
    # they compile with adornment-model's `:plain` engine (no generated code, so building an app
    # stays cheap), inherited by every subclass.
    class HTTPError < Error
      include Adornment::Model[frozen: false, extra: :forbid, engine: :plain]

      class << self
        # A subclass of this error class with some settings: `class NotFoundError < HTTPError[status: 404]`.
        # Each is a class method of it (`status`, `headers`, `code`, `title`, `description`), so a class may define
        # one itself: `def self.title = "No such item"`.
        # @param config [Hash] `status:` (100..599), `headers:` (response header name => value type),
        #   `code:`, `title:` and `description:`
        # @return [Class]
        # @raise [ArgumentError] for unknown keys and invalid values
        def [](**config)
          BuilderOptions.check!("HTTPError", config, ErrorSettings::RULES)
          base = Class.new(self)
          Adornment.immutable_copy(config).each do |key, value|
            next base.define_singleton_method(key) { value } unless ErrorSettings::OWN.include?(key)

            # of the class written on the brackets, not of its subclasses
            base.define_singleton_method(key) { equal?(base) || superclass.equal?(base) ? value : super() }
          end
          base
        end

        # @return [Integer, nil] inherited
        def status = nil

        # @return [Hash{String => Class}] the declared response headers, name => value type
        #   (inherited); the values are the instance's {#headers}
        def headers = ErrorSettings::EMPTY

        # @return [String] the class's name: `NotFoundError` => "not_found" (derived once the class
        #   is named)
        def code = @__api_code || derived_code

        # @return [String] the status's reason phrase
        def title = STATUS_REASONS.fetch(status.to_i, "HTTP Error")

        # @return [String, nil] when the error is answered, for its response in the document
        def description = nil

        # Answers `exception` (and its subclasses) with this error. The block receives the
        # exception and returns this error's field values, plus optionally `source:` (an input
        # path, see {#at}) and `detail:`. Without a block, each field is read from the exception's
        # reader of the same name. Apps built afterwards use the mapping.
        # @param exception [Module] an exception class (or a module exceptions include)
        # @return [void]
        def from(exception, &block)
          raise ArgumentError, "from takes an exception class, got #{exception.inspect}" unless exception.is_a?(Module)

          problem = ErrorSettings.mapping_problem(exception)
          raise ArgumentError, "from: #{problem}" if problem

          frame = caller_locations(1, 1).first
          mapping = ErrorSettings::Mapping.new(exception: exception, error: self, block: block, location: "#{frame.path}:#{frame.lineno}".freeze)
          @__api_from = [*mappings, mapping].freeze
          nil
        end

        # @return [Array<ErrorSettings::Mapping>] this class's own `from` declarations
        def mappings = @__api_from || ErrorSettings::NONE

        # `raise NotFoundError, "no such item"`: the detail as the message.
        def exception(detail = nil) = detail.nil? ? new : new.with_detail(detail)

        private

        # Kept once the class has a name, so answering an error does not derive it again.
        def derived_code
          base = (name || "http_error").split("::").last
          code = base.gsub(/([a-z\d])([A-Z])/, '\1_\2').gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').downcase.delete_suffix("_error").freeze
          name ? (@__api_code = code) : code
        end
      end

      # @return [Integer, nil]
      def status = self.class.status

      # @return [String]
      def code = self.class.code

      # @return [String]
      def title = self.class.title

      # @return [String] what the renderer shows as the message; override it for a computed text
      def detail = @__api_detail || title

      def message = detail
      def to_s = detail

      # @return [Hash{String => Object}] response header values (for the headers the class
      #   declares); override it, or set them with {#with_headers}
      def headers = @__api_headers || ErrorSettings::EMPTY

      # @return [Array<Symbol, String, Integer>, nil] the input the error is about, as a path of
      #   the action's parameters (`[:order, :quantity]`), set with {#at}
      def source = @__api_source

      # @return [Hash{Symbol => Object}] the fields, as the renderer shows them: each under its
      #   `key:` (frozen and empty for an error without fields)
      def meta = self.class.schema[:fields].empty? ? ErrorSettings::EMPTY : to_wire.transform_keys(&:to_sym)

      # @return [Exception, nil] the exception this error was converted from (`from` or an
      #   `ExceptionHandler`), for logs
      attr_accessor :__api_origin

      # @param path [Array<Symbol, String, Integer>] a parameter name, then field names and indexes
      # @return [self]
      def at(*path)
        @__api_source = path.freeze
        self
      end

      # @param text [String]
      # @return [self]
      def with_detail(text)
        @__api_detail = text.to_s.dup.freeze
        self
      end

      # @param values [Hash{String => Object}]
      # @return [self]
      def with_headers(values)
        @__api_headers = values.to_h { |name, value| [name.to_s, value] }.freeze
        self
      end

      # `raise error, "gone"`: a copy of the error with the text as its detail. `raise error` raises
      # the error itself.
      # @return [HTTPError]
      def exception(detail = nil) = detail.nil? ? self : clone.with_detail(detail)

      # Identity, as for any exception (the model compares field values).
      def ==(other) = equal?(other)
      alias eql? ==
      def hash = ErrorSettings::OBJECT_HASH.bind_call(self)
    end

    # Raised by an action or a dependency to answer with the app's validation error response
    # (422), like a parameter that failed validation. Implicitly declared: it never needs `Raises`.
    #
    #   raise Adornment::API::RequestValidationError.new(details: [
    #     Adornment::API::ErrorDetail.new(type: "value_error", loc: ["body", "grant_type"], msg: "Unsupported grant type")
    #   ])
    class RequestValidationError < HTTPError[status: 422, code: "validation_failed"]
      # @return [Array<ErrorDetail>]
      Field(List[Any])
      attr_reader :details

      # @api private
      # @param details [Array<ErrorDetail>] what the app itself found: `new` would validate them
      # @return [RequestValidationError]
      def self.of(details) = allocate.__send__(:of, details)

      def detail = @__api_detail || details.map { |d| "#{d.loc.join('.')}: #{d.msg}" }.join("; ")

      private

      def of(details)
        @details = details.freeze
        self
      end
    end

    # A request the action cannot read (a JSON:API `include` or `fields` that does not fit).
    class BadRequest < HTTPError[status: 400]; end

    # No route matches the path.
    class NotFound < HTTPError[status: 404]; end

    # The path matches, the method does not; `Allow` lists the methods it has.
    class MethodNotAllowed < HTTPError[status: 405, headers: { "Allow" => String }]; end

    # JSON:API: every `Accept` range of its media type has parameters.
    class NotAcceptable < HTTPError[status: 406]; end

    # JSON:API: the request's `Content-Type` is its media type with parameters.
    class UnsupportedMediaType < HTTPError[status: 415]; end

    # An exception nothing maps, or a response that does not match its declaration. The framework
    # builds it without a detail, so nothing about the exception is shown; a detail given when
    # raising it explicitly is rendered like any error's.
    class InternalError < HTTPError[status: 500, code: "internal_server_error"]; end
  end
end
