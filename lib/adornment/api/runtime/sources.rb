# frozen_string_literal: true

require "stringio"

module Adornment
  module API
    # Everything that runs per request. These objects are built by {Compiler} when the app is
    # built and are frozen; per-request state lives only in a {Context}.
    # @api private
    module Runtime
      # A value that is absent from its source (a missing key, or no request body at all).
      MISSING = Object.new.freeze
      NONE = [].freeze
      NO_DETAILS = [].freeze

      # The request sources parameters read: the query string, the body (JSON or form), cookies
      # and headers. Each is read at most once per request.
      #
      # Query strings and URL-encoded forms are parsed flat, keeping repeated keys in wire order
      # (`tag=a&tag=b` => `{"tag" => ["a", "b"]}`); no bracket syntax is interpreted, so `ids[]` is
      # a key of its own; only the fields of a `Query[Model]` that hold objects are read through Rack's
      # nested syntax (`q[name][like]=a`). Multipart bodies go through Rack's multipart parser with {FlatParams},
      # which collects repeated part names the same way.
      module Sources
        JSON_MEDIA = %r{\Aapplication/(?:[\w.-]+\+)?json\z}i
        URLENCODED = "application/x-www-form-urlencoded"
        MULTIPART = "multipart/form-data"
        FORM_MEDIA = [URLENCODED, MULTIPART].freeze
        # Parser errors of the installed Rack (ParamsTooDeepError and QueryLimitError are not in
        # every Rack 2.2 release).
        QUERY_ERRORS = %i[ParameterTypeError InvalidParameterError ParamsTooDeepError QueryLimitError]
                       .select { |name| ::Rack::QueryParser.const_defined?(name) }
                       .map { |name| ::Rack::QueryParser.const_get(name) }.freeze
        MULTIPART_ERRORS = %i[MultipartPartLimitError MultipartTotalPartLimitError BoundaryTooLongError Error]
                           .select { |name| ::Rack::Multipart.const_defined?(name) }
                           .map { |name| ::Rack::Multipart.const_get(name) }.uniq.freeze
        EMPTY = {}.freeze

        # env keys of what is memoized in the env, which is shared with security schemes (they
        # receive only the Rack request) and with Rack itself (`request.body` reads the copy).
        BODY_KEY = "adornment.api.body"
        QUERY_KEY = "adornment.api.query"
        # The tempfiles the multipart parser created for this request; closed and unlinked when
        # the response body is closed (or at once when the request fails).
        TEMPFILES_KEY = "adornment.api.tempfiles"

        # Headers that Rack keeps without the HTTP_ prefix.
        CONTENT_HEADERS = { "content-type" => "CONTENT_TYPE", "content-length" => "CONTENT_LENGTH" }.freeze

        # A source that could not be read: its issue is reported once, by the phase that reads it
        # first, and the parameters that read it are skipped.
        Failure = Data.define(:issue)

        # The query parser Rack's multipart parser is given: it collects every part under its
        # plain name, repeated names into an Array in wire order, instead of Rack's nested
        # (`a[b]`, `a[]`) normalization. Rack 2 calls `normalize_params` with a depth limit as a
        # fourth argument, Rack 3 without it.
        module FlatParams
          # The per-parse collector (`make_params` in Rack's protocol).
          class Collector
            def initialize
              @params = {}
            end

            def add(name, value)
              current = @params.fetch(name, MISSING)
              @params[name] = if current.equal?(MISSING) then value
                              elsif current.is_a?(Array) then current << value
                              else [current, value]
                              end
            end

            def to_params_hash = @params
          end

          class << self
            def make_params = Collector.new

            def normalize_params(params, name, value, _depth = nil)
              params.add(name.to_s, value)
            end

            # Rack 2's parser reads this to pass it to `normalize_params`.
            def param_depth_limit = ::Rack::Utils.param_depth_limit
          end
        end

        # The tempfiles of a request's multipart body, from the parser to the end of the response.
        module Tempfiles
          class << self
            # Closes and unlinks the request's multipart tempfiles: after the response body is closed,
            # or at once when the request failed.
            # @return [Array] the response, its body wrapped when there are files to clean up
            def release(env, response)
              files = env[TEMPFILES_KEY]
              return response if files.nil? || files.empty?

              [response[0], response[1], ::Rack::BodyProxy.new(response[2]) { cleanup(env) }]
            end

            def cleanup(env)
              files = env.delete(TEMPFILES_KEY) or return
              files.each do |file|
                file.close!
              rescue StandardError
                nil
              end
            end
          end
        end

        class << self
          def failure(type, message, ctx = nil)
            Failure.new(issue: Schema::Issue.new(type: type, path: NONE, message: message, input: nil, ctx: ctx))
          end

          # Text a server hands over as bytes (a path segment, a header value), as the UTF-8 text it
          # is. Bytes that are not UTF-8 stay as they are: a String parameter refuses them.
          # @param value [String, nil]
          # @return [String, nil] `value` itself when it is UTF-8 already
          def text(value)
            value.nil? || value.encoding == Encoding::UTF_8 ? value : value.dup.force_encoding(Encoding::UTF_8)
          end

          # @return [Hash{String => String}, Failure] the request's cookies
          def cookies(request)
            raw = request.env["HTTP_COOKIE"]
            return failure("cookie_invalid", "Malformed Cookie header: it holds a NUL byte") if raw && Scan.nul?(raw)

            request.cookies
          end

          # The query string, flat, with repeated keys kept. Memoized in the env.
          # @return [Hash{String => String, Array<String>, nil}, Failure]
          def query(env)
            env[QUERY_KEY] ||= flat(env[::Rack::QUERY_STRING].to_s, "query_invalid", "Malformed query string")
          end

          # The query string as Rack nests it (`q[name][like]=a`), for the object fields of a model
          # whose other fields {query} has read (it refuses a NUL byte).
          # @return [Hash{String => Object}, Failure]
          def nested_query(env)
            ::Rack::Utils.default_query_parser.parse_nested_query(env[::Rack::QUERY_STRING].to_s, "&")
          rescue *QUERY_ERRORS, ArgumentError => e
            failure("query_invalid", "Malformed query string: #{e.message}")
          end

          # The raw body, read once; the Rack input is replaced by a rewindable copy, so Rack's own
          # parsers and `request.body` can read it again.
          # @return [String]
          def body_text(env)
            env[BODY_KEY] ||= begin
              input = env[::Rack::RACK_INPUT]
              bytes = input ? input.read.to_s : +""
              env[::Rack::RACK_INPUT] = StringIO.new(bytes)
              bytes.freeze
            end
          end

          # @param reader [#read, nil] {ModelAdapter#text} of the model that the whole body is
          # @return [Object, MISSING, Failure] the parsed JSON body; MISSING when there is no body
          #   (an explicit `null` is nil); the model's instance when `reader` gives it
          def body(request, reader = nil)
            text = body_text(request.env)
            return MISSING if text.strip.empty?

            media = request.media_type
            return failure("media_type", "Expected application/json, got #{media.inspect}") unless media&.match?(JSON_MEDIA)

            instance = reader&.read(text)
            return instance if instance

            return failure("json_invalid", "JSON decode error", { error: Scan::TOO_LONG }) if Scan.long_number?(text)

            JSON.parse(text)
          rescue JSON::ParserError => e
            failure("json_invalid", "JSON decode error", { error: e.message.lines.first.strip })
          end

          # @return [Hash, Failure] the form fields, flat; multipart files are Hashes with a :tempfile
          def form(request)
            env = request.env
            media = request.media_type
            return multipart(env) if media == MULTIPART
            return EMPTY if media.nil? && body_text(env).empty?
            return failure("media_type", "Expected #{FORM_MEDIA.join(' or ')}, got #{media.inspect}") unless media == URLENCODED

            flat(body_text(env), "form_invalid", "Malformed form body")
          end

          # Parses a multipart body with Rack's parser and {FlatParams}. Every tempfile it creates
          # is recorded in the env (see {cleanup}), also when parsing fails half way.
          # @return [Hash, Failure]
          def multipart(env)
            files = (env[TEMPFILES_KEY] ||= [])
            factory = lambda do |filename, content_type|
              file = ::Rack::Multipart::Parser::TEMPFILE_FACTORY.call(filename, content_type)
              files << file
              file
            end
            input = env[::Rack::RACK_INPUT]
            input.rewind if input.respond_to?(:rewind)
            length = env["CONTENT_LENGTH"]&.to_i
            info = parse_multipart(input, length, env["CONTENT_TYPE"], factory) or
              return failure("form_invalid", "Malformed multipart body: a part could not be read")
            params = info.params or return EMPTY
            field = params.find { |name, value| name.include?("\0") || Scan.nul_part?(value) }
            field ? failure("form_invalid", "Malformed multipart body: field #{field.first.inspect} holds a NUL byte") : params
          rescue *QUERY_ERRORS, *MULTIPART_ERRORS, EOFError => e
            failure("form_invalid", "Malformed multipart body: #{e.message}")
          end

          # Rack's parser answers a body it does not expect with its own errors, which {multipart}
          # reports, and fails on some with an error of Ruby's (a part with no name: NoMethodError
          # in Rack 3.2). Those are the body's fault too.
          # @return [Rack::Multipart::Parser::MultipartInfo, nil] nil when the parser broke
          def parse_multipart(input, length, content_type, factory)
            ::Rack::Multipart::Parser.parse(input, length, content_type, factory, ::Rack::Multipart::Parser::BUFSIZE, FlatParams)
          rescue NoMethodError, TypeError, ::Encoding::CompatibilityError
            nil
          end

          # @return [String] the env key of a header name (`X-Trace-Id` => `HTTP_X_TRACE_ID`)
          def header_key(name)
            CONTENT_HEADERS.fetch(name.downcase) { "HTTP_#{name.upcase.tr('-', '_')}" }
          end

          private

          def flat(text, type, label)
            return failure(type, "#{label}: it holds a NUL byte") if Scan.nul?(text)

            ::Rack::Utils.default_query_parser.parse_query(text, "&", &Scan::UNESCAPE)
          rescue *QUERY_ERRORS, ArgumentError => e
            failure(type, "#{label}: #{e.message}")
          end
        end
      end
    end
  end
end
