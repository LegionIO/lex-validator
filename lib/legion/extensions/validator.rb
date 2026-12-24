# frozen_string_literal: true

require 'legion/extensions/validator/version'
require 'legion/extensions/validator/settings'
require 'legion/extensions/validator/helpers/quality_gate'
require 'legion/extensions/validator/helpers/test_runner'
require 'legion/extensions/validator/helpers/review_orchestrator'
require 'legion/extensions/validator/runners/validator'

module Legion
  module Extensions
    module Validator
      extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

      def self.llm_required?(**) = false
      def self.remote_invocable?(**) = false
      def self.mcp_tools?(**) = false
    end
  end
end
