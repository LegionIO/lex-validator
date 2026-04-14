# frozen_string_literal: true

require_relative 'validator/version'
require_relative 'validator/helpers/quality_gate'
require_relative 'validator/helpers/test_runner'
require_relative 'validator/helpers/review_orchestrator'
require_relative 'validator/runners/validator'

if defined?(Legion::Transport::Exchange)
  require_relative 'validator/transport/exchanges/validator'
  require_relative 'validator/transport/queues/validator'
end

require_relative 'validator/actors/validator'

module Legion
  module Extensions
    module Validator
      extend Legion::Extensions::Core if defined?(Legion::Extensions::Core)

      def self.llm_required?
        true
      end
    end
  end
end
