# frozen_string_literal: true

require "json"
require "rack"
require "adornment/core"
require "adornment/model"

require_relative "api/version"
require_relative "api/http"
require_relative "api/limits"
require_relative "api/builder_options"
require_relative "api/errors"

module Adornment
  # HTTP APIs for Rack, declared with adornment-core annotations. See {App},
  # {Endpoint} and the README.
  #
  # The code is organized by when it runs:
  # - declaration time: the annotation types ({Get}, {Output}, {Parameters}, ...), {Endpoint},
  #   {Security} schemes, {HTTPError} and {ErrorHandlers}, used in class bodies; models are
  #   adornment-model classes ({ModelAdapter}) or any other registered schema;
  # - build time: {App#initialize} runs the {Compiler}, which reads every `Params` and compiles
  #   frozen runtime objects, and the {OpenAPI} generator;
  # - request time: {App#call}, {Runtime::Router} and {Runtime::Handler}, which use only what the
  #   compiler built and never call adornment-core.
  module API
    # Input to the `App[generate_unique_id:]` callable for each route:
    # the endpoint class, the method name, the HTTP method ("GET"), the full path and the tags.
    RouteInfo = Data.define(:endpoint, :name, :verb, :path, :tags)

    class << self
      # Default operation ID: method name, path and HTTP method, with every non-word
      # character replaced by `_`: `show` on `GET /items/{id}` => "show_items__id__get".
      # @param route [RouteInfo]
      # @return [String]
      def generate_unique_id(route) = "#{route.name}#{route.path}_#{route.verb.downcase}".gsub(/[^\p{Word}]/, "_")

      # Lowercases the text, then capitalizes ASCII letters following non-letter boundaries:
      # "bearer" => "Bearer", "x-token" => "X-Token", "item_id" => "Item_Id".
      # @return [String]
      def title(text) = text.downcase.gsub(/(?<![A-Za-z])[a-z]/, &:upcase)

      # Default display title for a field: "item_id" => "Item Id".
      # @return [String]
      def field_title(name) = title(name.to_s).tr("_", " ")
    end
  end
end

require_relative "api/types"
require_relative "api/schema"
require_relative "api/casing"
require_relative "api/model"
require_relative "api/annotations"
require_relative "api/error_handlers"
require_relative "api/marker"
require_relative "api/parameters"
require_relative "api/deps"
require_relative "api/security"
require_relative "api/signatures"
require_relative "api/validation"
require_relative "api/json_api"
require_relative "api/endpoint"
require_relative "api/response"
require_relative "api/runtime/scan"
require_relative "api/runtime/sources"
require_relative "api/runtime/context"
require_relative "api/runtime/router"
require_relative "api/runtime/params"
require_relative "api/runtime/nodes"
require_relative "api/runtime/outputs"
require_relative "api/runtime/locations"
require_relative "api/error_renderer"
require_relative "api/runtime/errors"
require_relative "api/runtime/handler"
require_relative "api/runtime/docs"
require_relative "api/security/scheme"
require_relative "api/security/api_key"
require_relative "api/security/http"
require_relative "api/security/oauth2"
require_relative "api/security/open_id_connect"
require_relative "api/security/mutual_tls"
require_relative "api/compiler"
require_relative "api/compiler/adapters"
require_relative "api/compiler/parameters"
require_relative "api/compiler/dependencies"
require_relative "api/compiler/outputs"
require_relative "api/openapi"
require_relative "api/app/swagger_ui"
require_relative "api/app/config"
require_relative "api/app"

Adornment::API::Schema.register(Adornment::Model::InstanceMethods, Adornment::API::ModelAdapter)
Adornment::API::Schema.register(Adornment::API::JSONAPI::Document, Adornment::API::JSONAPI::RequestAdapter)
