# frozen_string_literal: true

# Mutual TLS: the client's certificate.
module Adornment
  module API
    class Security
      # Mutual TLS. The handshake checks the client's certificate before the request reaches Rack;
      # the value is what the server put in the Rack env under `env:`: an
      # `OpenSSL::X509::Certificate` from Puma ("puma.peercert"), PEM text from WEBrick
      # ("SSL_CLIENT_CERT"), or a header a proxy sets ("HTTP_X_CLIENT_CERT"). Read a header only
      # behind a proxy that replaces what the client sent in it: anyone can send one.
      class MutualTLS < Scheme
        def initialize(env:, scheme_name: nil, description: nil, auto_error: true, extra: {})
          Security.check!("MutualTLS.new", { env: env }, { env: :string })
          configure("MutualTLS.new", { scheme_name: scheme_name, description: description, auto_error: auto_error, extra: extra },
                    read: :env, key: env.dup.freeze, parse: :object, challenge: "MutualTLS", openapi: { type: "mutualTLS" })
        end
      end
    end
  end
end
