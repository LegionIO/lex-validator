# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Actor
        class Validator < Legion::Extensions::Actors::Subscription
          remote_invocable false

          def runner_function
            'validate'
          end
        end
      end
    end
  end
end
