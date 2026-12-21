# frozen_string_literal: true

# Loaded by parameters_spec: an endpoint class built inside a method (its Params is metadata, so
# nothing needs the source).
module FactoryEndpoints
  class MadeOut
    include Adornment::Model[extra: :forbid]

    Field Integer
    attr_reader :id
  end

  def self.build
    Class.new do
      include Adornment::API::Endpoint

      Get "/made/{id}"
      Output MadeOut
      Params id: Adornment::API::Parameters::Path[Integer] # a block body: constants resolve lexically
      def show(id:) = { id: id }
    end
  end
end
