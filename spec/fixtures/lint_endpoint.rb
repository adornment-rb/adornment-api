# frozen_string_literal: true

# Loaded by registry_spec. In a class body where `Operation` is not in scope, a bare `Operation`
# raises NameError at load time. Where it is in scope (here, lexically inside Adornment::API), it is
# a silent constant read that declares nothing; the lint finds it. `Operation()` is the call.
module Adornment
  module API
    class LintFixtureEndpoint
      include Endpoint

      Get "/lint"
      Operation
      Output nil
      def lint = nil
    end
  end
end
