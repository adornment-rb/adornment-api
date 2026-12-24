# frozen_string_literal: true

module Adornment
  module API
    # Credential extraction and security requirements. This class is both a parameter marker
    # and the namespace for the built-in security schemes:
    #
    #   OAUTH2 = Adornment::API::Security::OAuth2PasswordBearer.new(token_url: "/token")
    #
    #   Params token: Security[OAUTH2]                                     # the extracted value
    #   def me(token:) = ...
    #   Params user: Security[CurrentUser, scopes: ["items:read"]]          # a Dep with scopes
    #   def index(user:) = ...
    #
    # Schemes only extract credentials from the request, answer 401 when they are missing (with
    # `auto_error: true`, the default) and describe themselves in OpenAPI. Verifying passwords,
    # signatures or tokens is the application's responsibility, typically in a dependency class.
    #
    # `Security[...]` takes a scheme instance or dependency class and optional `scopes:`.
    # Set `cache: false` to resolve it again for each declaration that requests it.
    # `Security.scoped(...)` declares a scoped requirement in a `dependencies:` list.
    #
    # Schemes are grouped by credential type in the security/ directory.
    class Security
      # `Security.scoped(CurrentUser, scopes: ["items:read"])` in `dependencies:`.
      Requirement = Data.define(:dependency, :scopes) do
        def inspect = "Security.scoped(#{dependency.inspect}, scopes: #{scopes.inspect})"
        alias_method :to_s, :inspect
      end

      # The value of `SecurityScopes`: every scope required by the `Security[...]` declarations on
      # the path to the dependency that requests it.
      SecurityScopes = Data.define(:scopes) do
        # @return [String] the scopes separated by spaces (for a `WWW-Authenticate` header)
        def scope_str = scopes.join(" ")
      end

      # Raised when a scheme rejects missing or malformed credentials; produces HTTP 401 with the
      # scheme's `WWW-Authenticate` challenge. Implicitly declared (like 422): it never needs `Raises`.
      #
      #   raise NotAuthenticated, "Bearer"
      class NotAuthenticated < HTTPError[status: 401, title: "Not authenticated", headers: { "WWW-Authenticate" => String }]
        # @param challenge [String] the `WWW-Authenticate` challenge
        def self.exception(challenge = nil) = new.with_headers("WWW-Authenticate" => challenge)

        # @return [String, nil] the `WWW-Authenticate` challenge
        def challenge = headers["WWW-Authenticate"]
      end

      # Argument rules of the scheme constructors: rule => the problem (nil when the value is valid).
      RULES = {
        string: -> (v) { "must be a non-empty String" unless v.is_a?(String) && !v.empty? },
        optional_string: -> (v) { "must be a String or nil" unless v.nil? || v.is_a?(String) },
        # a key of `components.securitySchemes`
        optional_name: -> (v) { "must be a non-empty String or nil" unless v.nil? || (v.is_a?(String) && !v.empty?) },
        boolean: -> (v) { "must be true or false" unless [true, false].include?(v) },
        # the name of an Authorization scheme (a token of RFC 9110): with a space in it, no request could match
        auth_scheme: -> (v) { "must be one word, such as \"Token\"" unless v.is_a?(String) && v.match?(/\A[\w!#$%&'*+.^`|~-]+\z/) },
        scopes: lambda do |v|
          "must be a Hash of scope name => description Strings" unless v.is_a?(Hash) && v.all? { |k, d| k.is_a?(String) && d.is_a?(String) }
        end,
        # Specification Extensions: every other field of a scheme has a keyword of its own
        extensions: lambda do |v|
          next if v.is_a?(Hash) && v.keys.all? { |k| k.to_s.start_with?("x-") } && Model::JSONSchema.json_value?(v)

          "must be a Hash of fields that start with x- (plain data)"
        end,
        scope_list: -> (v) { "must be an Array of Strings" unless v.is_a?(Array) && v.all?(String) },
        flows: -> (v) { "must be a Hash of OAuth2 flows (#{FLOWS.keys.join(', ')})" unless v.is_a?(Hash) && (v.keys - FLOWS.keys).empty? }
      }.freeze

      class << self
        # @raise [ArgumentError] when a value breaks its rule
        # @api private
        def check!(label, values, rules)
          rules.each do |key, rule|
            problem = RULES.fetch(rule).call(values[key])
            raise ArgumentError, "#{label} #{key}: #{problem}, got #{values[key].inspect}" if problem
          end
        end

        # @param dependency [Class, Scheme]
        # @param scopes [Array<String>]
        # @return [Requirement] a `dependencies:` entry with scopes
        # @raise [ArgumentError]
        def scoped(dependency, scopes:)
          unless dependency.is_a?(Class) || dependency.is_a?(Scheme)
            raise ArgumentError, "Security.scoped takes a dependency class or a security scheme, got #{dependency.inspect}"
          end

          check!("Security.scoped", { scopes: scopes }, { scopes: :scope_list })
          Requirement.new(dependency: dependency, scopes: Adornment.immutable_copy(scopes))
        end

        # Security requirements for an operation: every scheme reachable through its dependencies,
        # with the scopes required along that path. Traversal is depth first, visiting each
        # documentation key once.
        # @param roots [Array<Runtime::Node>]
        # @return [Array(Scheme, Array<String>)]
        # @api private
        def requirements(roots)
          visited = {}
          found = []
          stack = roots.reverse
          until stack.empty?
            node = stack.pop
            next if visited[node.doc_key]

            visited[node.doc_key] = true
            found << [node.target, node.scopes] if node.target.is_a?(Scheme)
            stack.concat(node.children.reverse)
          end
          found
        end

        # @return [String, nil] why `entry` cannot be a `dependencies:` entry
        # @api private
        def entry_problem(entry)
          return nil if entry.is_a?(Class) || entry.is_a?(Scheme) || entry.is_a?(Requirement)

          "entries must be dependency classes, security schemes or Security.scoped(...), got #{entry.inspect}"
        end
      end
    end
  end
end
