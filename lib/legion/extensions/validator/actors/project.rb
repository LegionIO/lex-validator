# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Actor
        class Project < Legion::Extensions::Actors::Subscription
          use_runner true
          generate_task false
          check_subtask true
          manual_ack true
          prefetch 1
        end
      end
    end
  end
end
