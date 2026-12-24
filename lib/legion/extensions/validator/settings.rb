# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Validator
      def self.default_settings(**)
        {
          projects:                  {},
          quality_gate_threshold:    0.8,
          quality_weights:           { completeness: 0.35, correctness: 0.35, quality: 0.20, security: 0.10 },
          validator_timeout_seconds: 120,
          max_reviewers:             5,
          max_files:                 100,
          max_file_bytes:            1_048_576
        }
      end
    end
  end
end

Legion::Settings.get.load_module_settings(extensions: { validator: Legion::Extensions::Validator.default_settings })
