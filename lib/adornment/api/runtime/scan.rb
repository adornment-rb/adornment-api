# frozen_string_literal: true

require "cgi/escape"

module Adornment
  module API
    module Runtime
      # What the framework does with the text of a request itself: it decodes the parts of a query, and looks
      # for what it refuses, before the text is parsed and in a value of `Any`.
      # @api private
      module Scan
        NOT_A_DIGIT = /[^0-9]/n
        # The parts of a JSON text that digits can be in: a String, a comment (json 2 reads them) and a
        # number. The first two may have no end, so that no part is read twice.
        PARTS = %r{"(?>[^"\\]+|\\.)*(?:"|\\?\z)|/\*.*?(?:\*/|\z)|//[^\n]*|\d++}mn
        TOO_LONG = "a number of more than #{Limits::NUMBER_DIGITS} digits".freeze

        ESCAPED = /[%+]/
        BROKEN_ESCAPE = /%(?!\h\h)/
        # What Rack's parser decodes a name or a value with, instead of its own `URI` method: most have
        # nothing to decode, and the others are decoded in C. The same text and the same error.
        UNESCAPE = lambda do |text|
          if ESCAPED.match?(text)
            raise ArgumentError, "invalid %-encoding (#{text})" if BROKEN_ESCAPE.match?(text)

            # The encoding is given: without it cgi reads a setting that only "cgi/util" defines.
            text = ::CGI.unescape(text, Encoding::UTF_8)
          end
          text.force_encoding(Encoding::UTF_8)
        end

        class << self
          # A NUL byte is text no parameter means: it ends a C string, so what reads the value next
          # (a file name, a database driver, a log) may see less of it than was validated.
          # @param text [String] percent-encoded text (a query string, a form body, a Cookie header)
          # @return [Boolean] whether it holds a NUL byte, raw or as `%00`
          def nul?(text) = text.include?("\0") || text.include?("%00")

          # Whether JSON text holds a number too long to read ({Limits::NUMBER_DIGITS}). A text that
          # short cannot; one without such a run of digits does not; in any other, the digits may be
          # inside a String, where they are text, or a comment.
          def long_number?(text)
            return false unless text.bytesize > Limits::NUMBER_DIGITS

            bytes = text.b
            return false unless long_run?(bytes)

            bytes.scan(PARTS) { |part| return true if part.bytesize > Limits::NUMBER_DIGITS && !part.start_with?('"', "/") }
            false
          end

          # The first thing in a raw value that no response could say back: a Float that is not finite
          # (JSON reads `1e400` as infinity) or text that is not UTF-8. Types refuse both; an `Any` takes
          # every value, so a parameter that holds one is looked at here. So is a file sent as a form field: it
          # is no text, and `Upload` takes it. One, not all: there may be as many as the body has room for.
          # @param value [Object]
          # @param path [Array] where it is; the search leaves it at what it found
          # @return [Schema::Issue, nil] as adornment-model reports it for a typed value
          def unfit(value, path = [])
            case value
            when ::Float then issue(:finite_number, value, path) unless value.finite?
            when ::String then issue(:string_unicode, value, path) unless value.valid_encoding?
            when ::Array
              value.each_with_index do |item, index|
                found = unfit(item, path.push(index)) and return found
                path.pop
              end
              nil
            when ::Hash
              return issue(:string_type, value, path) if value.key?(:tempfile) # as Rack reads a file; JSON has String keys

              value.each do |key, item|
                found = unfit(key, path.push(key)) || unfit(item, path) and return found
                path.pop
              end
              nil
            end
          end

          # @param part [String, Hash, Array] a multipart field's text, a file part, or several of them
          # @return [Boolean] whether the text, or the file's name, holds a NUL byte
          def nul_part?(part)
            case part
            when ::Array then part.any? { |each| nul_part?(each) }
            when ::Hash then part[:filename].to_s.include?("\0")
            else part.to_s.include?("\0")
            end
          end

          private

          def issue(code, value, path) = Schema::Issue.new(type: code.name, path: path, message: Model::Messages::TEXT.fetch(code), input: value)

          # Whether there are more than {Limits::NUMBER_DIGITS} digits in a row. Such a run covers one of
          # every that many bytes and one, so only those are looked at, and the run around one that is a
          # digit is measured: the time follows the size of the text, whatever the runs in it.
          def long_run?(bytes)
            step = Limits::NUMBER_DIGITS + 1
            (step - 1).step(bytes.bytesize - 1, step).any? do |at|
              next false unless bytes.getbyte(at).between?(48, 57)

              before = bytes.rindex(NOT_A_DIGIT, at) || -1
              after = bytes.index(NOT_A_DIGIT, at) || bytes.bytesize
              after - before > step
            end
          end
        end
      end
    end
  end
end
