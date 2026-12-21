# frozen_string_literal: true

module Shop
  # Users, their bearer tokens and API keys. `Dep[UserRepository]` builds one per request.
  class UserRepository
    def initialize
      @store = Store.instance
    end

    # @return [User, nil]
    def find(id) = @store.users[id]

    # @raise [RecordNotFound]
    def find!(id) = find(id) || raise(RecordNotFound.new("user", id))

    # @return [Integer]
    def count = @store.users.size

    # @return [Token, nil]
    def token(token) = @store.tokens[token]

    # @return [User, nil]
    def find_by_api_key(key)
      @store.users.each_value.find { |user| user.api_key && Rack::Utils.secure_compare(user.api_key, key) }
    end

    # @return [User, nil] the user with these credentials
    def authenticate(email, password)
      user = @store.users.values.find { |each| each.email.casecmp?(email) }
      user if user && Rack::Utils.secure_compare(user.password_digest, Store.digest(password))
    end

    # @raise [DuplicateValue] when the email is taken
    def register(email:, name:, password:)
      @store.synchronize do
        raise DuplicateValue, email if @store.users.values.any? { |each| each.email.casecmp?(email) }

        id = @store.next_id(:users)
        @store.users[id] = User.new(id: id, email: email, name: name, password_digest: Store.digest(password), role: "customer",
                                    api_key: nil, addresses: {})
      end
    end

    # @param addresses [Hash{String => #line1, #city, #zip}, nil] replaces them all; nil keeps them
    def update_profile(user, name: nil, addresses: nil)
      @store.synchronize do
        user.name = name if name
        user.addresses = addresses.transform_values { |a| Address.new(line1: a.line1, city: a.city, zip: a.zip) } if addresses
        user
      end
    end

    # @param scopes [Array<String>] what the token grants
    # @return [String] a new bearer token
    def issue_token(user, scopes)
      token = SecureRandom.urlsafe_base64(24)
      @store.synchronize { @store.tokens[token] = Token.new(user_id: user.id, scopes: scopes.freeze) }
      token
    end
  end
end
