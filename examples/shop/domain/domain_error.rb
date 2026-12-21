# frozen_string_literal: true

module Shop
  # Domain errors: plain Ruby, raised by repositories and services. errors.rb maps them to HTTP
  # errors with `from`, so nothing below the endpoints knows about HTTP.
  class DomainError < StandardError; end
end
