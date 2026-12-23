# frozen_string_literal: true

module Adornment
  module API
    # What the framework itself refuses in a request, whatever the server and the models allow: the
    # limits that keep the work for a request in proportion to its size. They are far above what an
    # application sends, and not configurable.
    # @api private
    module Limits
      # The relationships one `include` path may follow (`author.boss.boss`): as deep as a model
      # nests by default.
      INCLUDE_DEPTH = 64
      # The paths one `include` may list.
      INCLUDE_PATHS = 256
      # The resources a JSON:API request body may be read into: this many, and
      # {RESOURCES_PER_INCLUDED} more for each resource it includes. A resource is read once for
      # every chain of relationships that leads to it, so a few resources that all link to each
      # other are read a number of times that grows with the factorial of their count.
      RESOURCES = 10_000
      RESOURCES_PER_INCLUDED = 4
      # The digits of one number in a JSON body. Reading a number takes time that grows with the
      # square of its digits: a megabyte of them takes the parser two thousand times as long as a
      # megabyte of text. The modulus of a 16384-bit key has under 5 000 digits.
      NUMBER_DIGITS = 10_000
      # The characters of a rejected String that an error document repeats (`meta.input`).
      ECHO = 200
      # The bits of a rejected Integer that an error document repeats; a wider one is left out.
      ECHO_BITS = 64
    end
  end
end
