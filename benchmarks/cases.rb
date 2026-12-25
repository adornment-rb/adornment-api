# frozen_string_literal: true

module BenchCases
  json = { "CONTENT_TYPE" => "application/json" }
  credentials = { "HTTP_AUTHORIZATION" => "Bearer good", "HTTP_X_KEY" => "k" }

  # The measured requests: name => [method, path, env options, expected status].
  ALL = {
    "GET /ping (no parameters)" => ["GET", "/ping", {}, 200],
    "GET /items/{id} (path + Dep)" => ["GET", "/items/3", {}, 200],
    "GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes)" => ["GET", "/service-name/offices/1/services/7", {}, 200],
    "GET /search (query list, header, cookie, list output)" =>
      ["GET", "/search?q=item&limit=5&tags=a&tags=c", { "HTTP_X_TRACE" => "t1", "HTTP_COOKIE" => "locale=de" }, 200],
    "POST /items (JSON body model)" =>
      ["POST", "/items", { **json, input: '{"name":"lamp","price":12.5,"tags":["a"],"dims":{"w":1,"h":2}}' }, 201],
    "GET /me (scheme + dependency class)" => ["GET", "/me", credentials, 200],
    "GET /scoped (SecurityScopes + dependencies:)" => ["GET", "/scoped", credentials, 200],
    "POST /items invalid (422, 5 errors)" => ["POST", "/items", { **json, input: '{"price":"cheap","tags":"x","dims":{"w":"y"}}' }, 422],
    "GET /items/{id} missing (declared 404)" => ["GET", "/items/99", {}, 404]
  }.freeze
end
