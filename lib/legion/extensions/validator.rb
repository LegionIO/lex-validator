# frozen_string_literal: true

require 'legion/settings'
require 'legion/settings/helper'
require 'legion/extensions/validator/version'

module Legion
  module Extensions
    module Validator
      extend Legion::Settings::Helper
      extend Legion::Extensions::Core if Legion::Extensions.const_defined?(:Core, false)

      def self.default_settings(**)
        # Import the documented pre-extension configuration at this one defaults
        # boundary. Native settings merging keeps explicit extension values first.
        validation = Legion::Settings.dig(:fleet, :validation)
        validation = {} unless validation.is_a?(Hash)
        llm = Legion::Settings.dig(:fleet, :llm)
        llm = {} unless llm.is_a?(Hash)
        weights = validation[:quality_weights]
        weights = weights.is_a?(Hash) ? weights.select { |_key, value| value } : {}

        {
          projects:                  {},
          runners:                   { project: { enabled: false, remote_invocable: true } },
          quality_gate_threshold:    validation[:quality_gate_threshold] || 0.8,
          quality_weights:           { completeness: 0.35, correctness: 0.35, quality: 0.20, security: 0.10 }.merge(weights),
          validator_timeout_seconds: llm[:validator_timeout_seconds] || 120,
          max_reviewers:             5,
          max_files:                 100,
          max_file_bytes:            1_048_576
        }
      end

      # Service preflight precedes autobuild defaults. Only explicit Project
      # admission selects durable custody; ordinary local validation needs no DB.
      def self.data_required?(**) = settings&.dig(:runners, :project, :enabled) == true

      def self.llm_required?(**) = false
    end
  end
end

Legion::Settings.get.load_module_settings(extensions: { validator: Legion::Extensions::Validator.default_settings })

require 'legion/extensions/validator/helpers/quality_gate'
require 'legion/extensions/validator/helpers/test_runner'
require 'legion/extensions/validator/helpers/review_orchestrator'
require 'legion/extensions/validator/runners/validator'
