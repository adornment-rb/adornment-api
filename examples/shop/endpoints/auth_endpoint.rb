# frozen_string_literal: true

module Shop
  class AuthEndpoint
    include Adornment::API::Endpoint[prefix: "/auth", tags: ["Auth"]]

    Post "/login"
    Operation summary: "Sign in with a session cookie", description: "For browsers."
    Output UserResponse, description: "The user who signed in; the session cookie is set"
    Raises InvalidCredentialsError
    Params credentials: Body[LoginRequest], request: Request, users: Dep[UserRepository], throttle: Dep[LoginThrottle]
    def login(credentials:, request:, users:, throttle:)
      user = signed_in(users, throttle, credentials.email, credentials.password)
      request.session.options[:renew] = true # a new session id on sign-in (session fixation)
      request.session["user_id"] = user.id
      user
    end

    Post "/token"
    Operation summary: "Get a bearer token",
              description: "OAuth2 password flow for API clients: the email is the username. The token grants the " \
                           "scopes asked for (`scope`) that the user may have; all of them when none is asked for."
    Output TokenResponse, description: "The token, and the scopes it grants"
    Raises InvalidCredentialsError
    Params form: Dep[Adornment::API::Security::OAuth2PasswordRequestForm], users: Dep[UserRepository], throttle: Dep[LoginThrottle]
    def token(form:, users:, throttle:)
      user = signed_in(users, throttle, form.username, form.password)
      scopes = form.scopes.empty? ? user.scopes : form.scopes & user.scopes
      { access_token: users.issue_token(user, scopes), token_type: "bearer", scope: scopes.join(" ") }
    end

    Post "/google"
    Operation summary: "Sign in with Google",
              description: "For browsers: sign in at Google first (the Authorize button), then call this with Google's " \
                           "token."
    Output UserResponse, description: "The user with the Google account's email address, a new customer on the first sign-in; " \
                                      "the session cookie is set"
    Params account: Security[GoogleAccount, scopes: Schemes::GOOGLE_SCOPES.keys], request: Request, users: Dep[UserRepository]
    def google(account:, request:, users:)
      user = users.find_or_register_verified(account.email)
      request.session.options[:renew] = true # a new session id on sign-in (session fixation)
      request.session["user_id"] = user.id
      user
    end

    Post "/logout"
    Operation summary: "Sign out"
    Output nil, status: 204, description: "Signed out, or was not signed in"
    Params request: Request
    def logout(request:)
      # Not `options[:drop]`: with a cookie store (config.ru) it writes no cookie, so the browser
      # keeps the signed one and stays signed in. clear + renew empties it with any store.
      request.session.clear
      request.session.options[:renew] = true
      nil
    end

    private

    def signed_in(users, throttle, email, password)
      user = users.authenticate(email, password)
      unless user
        throttle.failed!
        raise InvalidCredentialsError, "Email or password is incorrect"
      end
      throttle.succeeded!
      user
    end
  end
end
