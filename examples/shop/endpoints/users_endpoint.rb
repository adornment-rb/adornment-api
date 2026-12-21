# frozen_string_literal: true

module Shop
  class UsersEndpoint
    include Adornment::API::Endpoint[prefix: "/users", tags: ["Users"]]

    Post "/"
    Operation summary: "Register", description: "Creates a customer account; sign in afterwards."
    Output UserResponse, status: 201
    Raises ConflictError
    Params user: Body[RegisterRequest], users: Dep[UserRepository]
    def register(user:, users:) = users.register(email: user.email, name: user.name, password: user.password)

    Get "/me"
    Operation summary: "The signed-in user"
    Output UserResponse
    Params current: Dep[RequireUser]
    def me(current:) = current.user

    Patch "/me"
    Operation summary: "Change your profile", description: "Only the fields sent change; `addresses` replaces them all."
    Output UserResponse
    Params profile: Body[UpdateProfileRequest], users: Dep[UserRepository], current: Dep[RequireUser]
    def update_me(profile:, users:, current:)
      users.update_profile(current.user, name: profile.name, addresses: profile.addresses)
    end

    Get "/{id}"
    Operation summary: "Show a user", description: "The user themself and admins see the whole account; others its public part."
    Output OneOf[UserResponse, PublicUserResponse]
    Raises NotFoundError
    Params id: Path[Integer, ge: 1], users: Dep[UserRepository], current: Dep[CurrentUser]
    def show(id:, users:, current:)
      user = users.find!(id)
      viewer = current.user
      # A model instance answers as its own model: OneOf picks no other.
      return PublicUserResponse.new(id: user.id, name: user.name) unless viewer && (viewer.admin? || viewer.id == user.id)

      UserResponse.new(id: user.id, email: user.email, name: user.name, role: user.role,
                       addresses: user.addresses.transform_values(&:to_h))
    end
  end
end
