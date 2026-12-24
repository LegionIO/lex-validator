# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Helpers
        # Keep the HTTP exclusion hook outside the runner's registered functions.
        module LocalRoutes
          def skip_routes(**) = public_instance_methods(false)
        end
      end
    end
  end
end
