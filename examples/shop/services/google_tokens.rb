# frozen_string_literal: true

require "json"
require "net/http"

module Shop
  # What Google says about an access token it issued. One request to Google for each call: an app
  # with traffic keeps the answer until the token's `exp`.
  class GoogleTokens
    TOKENINFO = URI("https://oauth2.googleapis.com/tokeninfo")
    TIMEOUT = 5

    # @return [Hash, nil] `aud` (the client it was issued to), `scope`, `sub`, `email`,
    #   `email_verified`; nil when Google does not know the token, or it has expired
    # @raise [GoogleUnavailable]
    def info(token)
      response = Net::HTTP.start(TOKENINFO.host, TOKENINFO.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
        http.post(TOKENINFO.path, URI.encode_www_form(access_token: token)) # in the body: a URL ends up in logs
      end
      raise GoogleUnavailable, "Google answered #{response.code}" if response.is_a?(Net::HTTPServerError)

      JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)
    rescue SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, JSON::ParserError => e
      raise GoogleUnavailable, e.message
    end
  end
end
