# frozen_string_literal: true

require "tempfile"

module Adornment
  module API
    # Declared response bodies, headers and error responses, compiled when the app is built. One
    # body object per `Output` status; each knows how to turn the action's return value into a
    # Rack body, validating it first.
    module Outputs
      # Header value type => OpenAPI schema.
      HEADER_TYPES = {
        String => { "type" => "string" }.freeze,
        Integer => { "type" => "integer" }.freeze,
        Float => { "type" => "number" }.freeze
      }.freeze

      # Headers that are never "undeclared": set by the framework, cookies or the transport.
      UNTRACKED_HEADERS = %w[content-type content-length set-cookie].freeze

      # Return value class => conversion to a plain Hash.
      PLAIN = { Hash => -> (v) { v }, Data => -> (v) { v.to_h }, Struct => -> (v) { v.to_h } }.freeze # rubocop:disable Style/SymbolProc

      EMPTY_BODY = [].freeze

      # The statuses whose responses never have a body (RFC 9110): a server drops one, or sends
      # what the client then reads as the start of the next response.
      # @param status [Integer]
      def self.bodiless?(status) = status < 200 || status == 204 || status == 304

      # Rack 2 keeps the cookies of a response in one `Set-Cookie` value, a line each; Rack 3 in a list.
      COOKIE_LINES = ::Rack.release < "3"

      # A value of a body that JSON cannot hold.
      # @api private
      class NotJSON < StandardError; end

      # The `to_json` json gives every object: the text of its `to_s`.
      GENERIC_TO_JSON = Object.instance_method(:to_json).owner

      # JSON text of a response body. A field of a declared type holds what its type allows; an `Any`
      # field holds whatever the action returned, so the writer has the last word: it writes plain
      # data, Times and Dates (ISO 8601), numbers, and objects of classes with a `to_json` of their
      # own. It refuses a Float that is not finite, a String that is not UTF-8 text, and any object it
      # could only write as its `to_s` (`#<Order:0x000...>`).
      WRITER = ::JSON::Coder.new do |value, key|
        next value.to_s if key
        next Model::Temporal.iso(value) if Model::Temporal.value?(value)

        problem = Outputs.not_json(value)
        raise NotJSON, problem if problem

        ::JSON::Fragment.new(::JSON.generate(value))
      end

      class << self
        # @param value [Object] a rendered body
        # @param what [String] the operation's label
        # @return [String] its JSON text
        # @raise [ResponseValidationError] when it holds what JSON cannot
        def generate(value, what)
          WRITER.dump(value)
        rescue NotJSON, ::JSON::JSONError => e
          raise ResponseValidationError, "#{what} returned what JSON cannot hold: #{e.message}"
        end

        # @param value [Object] a value json does not write by itself
        # @return [String, nil] why the writer refuses it; nil when it writes it
        def not_json(value)
          case value
          when ::Float then "#{value}, a number that is not finite"
          when ::String then "a String that is not UTF-8 text (#{value.encoding}, #{value.bytesize} bytes)"
          when ::Numeric, ::Symbol then nil
          when ::Tempfile then "a Tempfile, which has no JSON form" # it passes `to_json` on to its File
          else
            klass = value.class # a delegator's may have no `to_json` at all
            own = klass.method_defined?(:to_json) && !klass.instance_method(:to_json).owner.equal?(GENERIC_TO_JSON)
            "a #{klass}, which has no JSON form" unless own
          end
        end

        # Whether a header value would end its line: a server writes a header as one line, and what
        # follows a line break is read as the next header, or as the body.
        # @param value [Object] a header's value (a list of them for a header sent several times)
        # @param lines [Boolean] whether the value is several, a line each ({COOKIE_LINES})
        def breaks_line?(value, lines: false)
          case value
          when String then value.include?("\r") || value.include?("\0") || (!lines && value.include?("\n"))
          when Array then value.any? { |item| breaks_line?(item) }
          else false
          end
        end

        # @return [Hash, nil]
        def plain(value)
          return value if value.instance_of?(Hash) # the common case, without walking ancestors

          value.class.ancestors.each do |mod|
            convert = PLAIN[mod]
            return convert.call(value) if convert
          end
          nil
        end

        def invalid!(what, issues)
          details = issues.map { |i| "#{i.path.empty? ? '(root)' : i.path.join('.')} #{i.message}" }
          raise ResponseValidationError, "#{what} does not match its schema: #{details.join('; ')}"
        end

        # Validates and renders one value with an adapter: adapters with `serialize` (models) take
        # any return value (a model instance, a Hash, an application object); others take a plain Hash.
        # @return [Schema::Result]
        def dump(adapter, value, what)
          return adapter.serialize(value) if adapter.respond_to?(:serialize)

          hash = plain(value) or raise ResponseValidationError, "#{what} returned #{value.class}, expected a Hash"
          adapter.dump(hash)
        end
      end

      # `Output Schema`: a JSON body validated and filtered by the schema.
      class SchemaBody
        # @return [Object] the schema adapter
        attr_reader :adapter
        # @return [String] the media type (`Output Model, type:`)
        attr_reader :type

        def initialize(adapter, type = JSON_TYPE)
          @adapter = adapter
          @type = type.dup.freeze
          @model = adapter.instance_of?(ModelAdapter) # rendered without a Schema::Result
          @text = adapter.text if @model
          freeze
        end

        # Validates the return value, sets its headers, returns the Rack body. A model instance
        # returned by the action is already valid: it is dumped, not validated again.
        # @return [Array<String>]
        def write(value, what, headers, _selection = nil)
          headers["content-type"] = @type
          [(@text && text(value)) || Outputs.generate(render(value, what), what)]
        end

        # @return [String, nil] the JSON text, when it can be written in one step ({ModelAdapter#text})
        def text(value) = @text.write(value)

        # @return [Hash]
        def render(value, what)
          if @model
            dumped = @adapter.render(value)
            return dumped unless dumped.instance_of?(Model::Failure)

            Outputs.invalid!(what, dumped.errors.map { |error| ModelAdapter.issue(error) })
          end
          result = Outputs.dump(@adapter, value, what)
          Outputs.invalid!(what, result.issues) unless result.success?
          result.value
        end
      end

      # `Output [Schema]`
      class ListBody < SchemaBody
        # @return [String, nil]
        def text(value)
          items = value.map { |item| super(item) || (return nil) } if value.instance_of?(Array)
          items && "[#{items.join(',')}]"
        end

        # @return [Array<Hash>]
        def render(value, what)
          raise ResponseValidationError, "#{what} returned #{value.class}, expected an Array" unless value.is_a?(Array)

          value.each_with_index.map { |item, index| super(item, "#{what} item #{index}") }
        end
      end

      # `Output AnyOf[A, B]`: an instance of one of the models renders as that model; any other
      # value by the first schema that accepts it.
      class AnyOfBody < SchemaBody
        # @return [Array<Object>] the schema adapters, in declaration order
        attr_reader :adapters

        def initialize(adapters, type = JSON_TYPE)
          @adapters = adapters
          super(nil, type)
        end

        # @return [Hash]
        def render(value, what)
          own = closest(value)
          candidates = own ? [own] : @adapters # an instance is never read through another model's readers
          issues = []
          candidates.each do |adapter|
            result = Outputs.dump(adapter, value, what)
            return result.value if result.success?

            issues.concat(result.issues)
          end
          Outputs.invalid!("#{what} (none of #{candidates.size} AnyOf schemas)", issues)
        end

        private

        # @return [ModelAdapter, nil] the model the value is an instance of; of several (a subclass
        #   and its parent), the closest to its class
        def closest(value)
          found = nil
          @adapters.each do |adapter|
            next unless adapter.is_a?(ModelAdapter) && value.is_a?(adapter.model)

            found = adapter if found.nil? || adapter.model < found.model
          end
          found
        end
      end

      # `Output nil, status: 204`: no body; the action must return nil.
      class Empty
        INSTANCE = new.freeze

        # @return [Array] an empty body
        def write(value, what, _headers, _selection = nil)
          return EMPTY_BODY if value.nil?

          raise ResponseValidationError, "#{what} is declared `Output nil` and must return nil, got #{value.class}"
        end
      end

      # `Output File, type: "text/csv"`: the action returns a String, or a Rack body (an object
      # responding to `each`, e.g. a `File`, closed by the server).
      class FileBody
        # @return [String] the media type
        attr_reader :type

        def initialize(type)
          @type = type.freeze
          freeze
        end

        # What has `each` and is no body: its items are not the Strings a server writes.
        NO_BODY = [Hash, Range, Struct, Set].freeze

        # @return [Array<String>, #each]
        def write(value, what, headers, _selection = nil)
          headers["content-type"] = @type
          return [value] if value.is_a?(String)
          return value if value.is_a?(Array) ? value.all?(String) : value.respond_to?(:each) && NO_BODY.none? { |type| value.is_a?(type) }

          raise ResponseValidationError, "#{what} is declared `Output File` and must return a String, an IO or a Rack body of Strings, " \
                                         "got #{value.is_a?(Array) ? 'an Array that holds other things' : value.class}"
        end
      end

      # `Output Redirect, status: 301`: the action returns the target URL, sent as `Location`.
      class RedirectBody
        INSTANCE = new.freeze

        # @return [Array] an empty body
        def write(value, what, headers, _selection = nil)
          unless value.is_a?(String)
            raise ResponseValidationError, "#{what} is declared `Output Redirect` and must return a URL String, got #{value.class}"
          end
          if Outputs.breaks_line?(value)
            raise ResponseValidationError, "#{what} is declared `Output Redirect`: the URL must not hold a line break or a NUL, got #{value.inspect}"
          end

          headers["location"] = value
          EMPTY_BODY
        end
      end

      # `Output JSONAPI[Resource]` (and `Output JSONAPI[[Resource]]`): a JSON:API 1.0
      # document ({JSONAPI.serialize}). Primary data is validated while the document is built
      # (related resources with it); a failure is a {ResponseValidationError}.
      class JSONAPIBody
        # @return [ModelAdapter] the output adapter of the resource model
        attr_reader :adapter
        # @return [Boolean] whether primary data is an Array
        attr_reader :collection
        # @return [Boolean] whether the request's `include`/`fields` are read
        attr_reader :selection
        # @return [Symbol, nil] the document's casing ({Casing}); nil: the declared names
        attr_reader :casing
        # @return [ModelAdapter, nil] the output adapter of the document's declared meta
        attr_reader :meta

        def initialize(adapter, collection:, selection:, meta: nil)
          @adapter = adapter
          @model = adapter.model
          @casing = adapter.casing
          @collection = collection
          @selection = selection
          @meta = meta
          freeze
        end

        # @return [Class] the resource model class
        attr_reader :model

        # @param selection [JSONAPI::Selection, nil] the request's, when read
        # @return [Array<String>]
        def write(value, what, headers, selection = nil)
          headers["content-type"] = JSONAPI::MEDIA_TYPE
          [Outputs.generate(document(value, what, selection), what)]
        end

        # @return [Hash]
        def document(value, what, selection)
          options = {}
          if value.is_a?(JSONAPI::Response)
            options = value.to_h.except(:data).compact
            value = value.data
          end
          if selection # the request's selection replaces the action's defaults
            options = options.except(:include, :fields)
            options[:include] = selection.include.empty? ? nil : include_paths(selection.include)
            options[:fields] = selection.fields
            options.compact!
          end
          if @collection && !(value.is_a?(Array) || value.respond_to?(:to_ary))
            raise ResponseValidationError, "#{what} returned #{value.class}, expected an Array of #{@model.name}"
          end

          JSONAPI.serialize(value, model: @model, collection: @collection, what: what, casing: @casing, meta_model: @meta, **options)
        rescue JSONAPI::Error, ArgumentError, Model::Casing::KeyConflict => e
          raise ResponseValidationError, "#{what}: #{e.message}"
        end

        private

        def include_paths(tree, prefix = nil)
          tree.flat_map do |name, subtree|
            path = prefix ? "#{prefix}.#{name}" : name.to_s
            [path, *include_paths(subtree, path)]
          end
        end
      end

      # `Output AnyOf[JSONAPI[A], JSONAPI[B]]`: resource instances go to the document of their class;
      # any other value to the first document that accepts it.
      class AnyOfDocumentsBody < JSONAPIBody
        # @return [Array<JSONAPIBody>] in declaration order
        attr_reader :bodies

        def initialize(bodies)
          @bodies = bodies
          super(bodies.first.adapter, collection: false, selection: false)
        end

        # @return [Hash]
        def document(value, what, selection)
          data = value.is_a?(JSONAPI::Response) ? value.data : value
          first = data.is_a?(Array) ? data.first : data
          own = @bodies.find { |body| first.is_a?(body.model) && body.collection == data.is_a?(Array) }
          return own.document(value, what, selection) if own

          problems = []
          @bodies.each do |body|
            return body.document(value, what, selection)
          rescue ResponseValidationError => e
            problems << e.message
          end
          raise ResponseValidationError, "#{what} matches none of #{@bodies.size} AnyOf documents: #{problems.join('; ')}"
        end
      end

      # Checks declared headers (required, typed) and reports undeclared ones.
      class HeaderSpec
        # @return [Hash{String => Array(String, Class)}] downcased name => [name, type]
        attr_reader :headers

        def initialize(headers)
          @headers = headers.to_h { |name, type| [name.to_s.downcase, [name.to_s, type].freeze] }.freeze
          freeze
        end

        # @return [Boolean] whether no header is declared
        def empty? = @headers.empty?

        # @param actual [Headers] rewritten in place with stringified values
        # @return [Array<String>] undeclared header names
        # @raise [ResponseValidationError] when a declared header is missing or mistyped, or any
        #   header's value would end its line
        def check!(actual, what)
          actual.each do |key, value|
            next unless Outputs.breaks_line?(value, lines: COOKIE_LINES && key == "set-cookie")

            raise ResponseValidationError, "#{what}: header #{key} must not hold a line break or a NUL, got #{value.inspect}"
          end
          @headers.each do |key, (name, type)|
            value = actual[key]
            raise ResponseValidationError, "#{what} must set the declared header #{name}" if value.nil?
            raise ResponseValidationError, "#{what}: header #{name} must be a #{type}, got #{value.inspect}" unless value.is_a?(type)

            actual[key] = value.to_s
          end
          actual.keys.reject { |k| @headers.key?(k) || UNTRACKED_HEADERS.include?(k) }
        end
      end

      # The `Output`s of an operation, by status.
      class Spec
        # @return [Hash{Integer => SchemaBody, ListBody, AnyOfBody, Empty, FileBody, RedirectBody}]
        attr_reader :responses
        # @return [Hash{Integer => HeaderSpec}]
        attr_reader :header_specs
        # @return [Integer] the status of the first `Output`
        attr_reader :default_status
        # @return [Array<Integer>]
        attr_reader :statuses
        # @return [Hash{Integer => String}] the `description:` of each `Output` that has one
        attr_reader :descriptions

        def initialize(responses, header_specs, default_status, descriptions)
          @descriptions = descriptions.freeze
          @responses = responses.freeze
          @statuses = responses.keys.freeze
          @header_specs = header_specs.freeze
          @default_status = default_status
          freeze
        end
      end

      # The compiled declaration of one {HTTPError} class an action may raise.
      class ErrorSpec
        # @return [Class] the declared error class
        attr_reader :klass
        attr_reader :status, :header_spec

        def initialize(klass)
          @klass = klass
          @status = klass.status
          @header_spec = HeaderSpec.new(klass.headers)
          freeze
        end
      end
    end
  end
end
