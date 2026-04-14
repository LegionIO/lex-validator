# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Helpers
        module QualityGate
          module_function

          WEIGHTS = {
            completeness: 0.35,
            correctness:  0.35,
            quality:      0.20,
            security:     0.10
          }.freeze

          DEFAULT_THRESHOLD = 0.8

          def score(completeness:, correctness:, quality:, security:)
            w = Legion::Settings.dig(:fleet, :validation, :quality_weights) || WEIGHTS

            aggregate = (
              (completeness * (w[:completeness] || WEIGHTS[:completeness])) +
              (correctness * (w[:correctness] || WEIGHTS[:correctness])) +
              (quality * (w[:quality] || WEIGHTS[:quality])) +
              (security * (w[:security] || WEIGHTS[:security]))
            ).round(3)

            {
              completeness: completeness,
              correctness:  correctness,
              quality:      quality,
              security:     security,
              aggregate:    aggregate
            }
          end

          def passing?(score:, threshold: nil)
            threshold ||= Legion::Settings.dig(:fleet, :validation, :quality_gate_threshold) || DEFAULT_THRESHOLD
            score[:aggregate] >= threshold
          end
        end
      end
    end
  end
end
