# frozen_string_literal: true

require_relative 'validator/version'
require_relative 'validator/helpers/quality_gate'
require_relative 'validator/helpers/test_runner'
require_relative 'validator/helpers/review_orchestrator'
require_relative 'validator/runners/validator'

module Legion
  module Extensions
    module Validator
      extend Legion::Extensions::Core if defined?(Legion::Extensions::Core)
    end
  end
end
