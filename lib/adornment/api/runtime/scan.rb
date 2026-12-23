# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # What the framework looks for in request text before it is parsed.
      # @api private
      module Scan
        # More digits in a row than a JSON number may have ({Limits::NUMBER_DIGITS}), and what tells
        # such a number from the same digits inside a String.
        LONG_NUMBER = /\d{#{Limits::NUMBER_DIGITS + 1}}/
        STRING_OR_LONG_NUMBER = /"(?>[^"\\]+|\\.)*"|\d{#{Limits::NUMBER_DIGITS + 1}}/m
        TOO_LONG = "a number of more than #{Limits::NUMBER_DIGITS} digits".freeze

        class << self
          # A NUL byte is text no parameter means: it ends a C string, so what reads the value next
          # (a file name, a database driver, a log) may see less of it than was validated.
          # @param text [String] percent-encoded text (a query string, a form body, a Cookie header)
          # @return [Boolean] whether it holds a NUL byte, raw or as `%00`
          def nul?(text) = text.include?("\0") || text.include?("%00")

          # Whether JSON text holds a number too long to read ({Limits::NUMBER_DIGITS}). A text that
          # short cannot; one without such a run of digits does not; in any other, the digits may be
          # inside a String, where they are text.
          def long_number?(text)
            return false unless text.bytesize > Limits::NUMBER_DIGITS

            bytes = text.b
            return false unless bytes.match?(LONG_NUMBER)

            bytes.scan(STRING_OR_LONG_NUMBER) { |token| return true unless token.start_with?('"') }
            false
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
        end
      end
    end
  end
end
