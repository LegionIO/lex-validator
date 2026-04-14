# frozen_string_literal: true

return unless defined?(Legion::Extensions::Actors::Subscription)

module Legion
  module Extensions
    module Validator
      module Actor
        class Validator < Legion::Extensions::Actors::Subscription
          def runner_function
            'validate'
          end

          def check_subtask?
            true
          end

          def generate_task?
            false
          end
        end
      end
    end
  end
end
