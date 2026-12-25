# frozen_string_literal: true

module Adornment
  module API
    module Runtime
      # The state of one request: built by a {Handler} only when its operation reads more than
      # path values (a source, a dependency, `Request`, `Response`, `SecurityScopes`), and
      # dropped with the request. Every part is built on first use.
      #
      # Keeping this out of the endpoint instance means actions see a plain object, and the
      # framework's per-request state has one owner whose lifetime is exactly the request.
      class Context
        UNREAD = Object.new.freeze

        # @return [Hash] the Rack env
        attr_reader :env
        # @return [Response, nil] the response, if an action or dependency asked for it
        attr_reader :response_state

        def initialize(env, handler)
          @env = env
          @handler = handler
          @request = nil
          @response_state = nil
          @body = UNREAD
          @form = UNREAD
        end

        # @return [::Rack::Request] what `Request` passes
        def request = @request ||= ::Rack::Request.new(@env)

        # @return [Response] what `Response` passes (kept as `response_state`, which the handler reads)
        def response = @response_state ||= Response.new(@handler.default_status, @handler.statuses) # rubocop:disable Naming

        # Ends what the injected {Response} can change. The response is written: what is set from now on would
        # go out unchecked, or not at all, so it raises.
        # @param written [Array] the Rack response
        # @return [Array] the same, its headers a copy that a middleware may still change
        def close(written)
          if @response_state
            written[1] = written[1].dup
            @response_state.headers.freeze
            @response_state.freeze
          end
          written
        end

        # @param kind [Symbol] :query, :nested_query, :header, :cookie, :body or :form
        # @return [Object] the source's data, or a {Sources::Failure}
        def source(kind)
          case kind
          when :query then Sources.query(@env)
          when :nested_query then Sources.nested_query(@env)
          when :header then @env
          when :cookie then Sources.cookies(request)
          when :body then @body.equal?(UNREAD) ? (@body = Sources.body(request, @handler.body_reader)) : @body
          else @form.equal?(UNREAD) ? (@form = Sources.form(request)) : @form
          end
        end

        # @return [Hash{Symbol => Object}] the validated constructor parameters of a dependency class
        def frame(klass) = ((@frames ||= {}.compare_by_identity)[klass] ||= {})

        # @return [Hash] the request's dependency instances, by node key (compared by identity)
        def cache = (@cache ||= {}.compare_by_identity)
      end
    end
  end
end
