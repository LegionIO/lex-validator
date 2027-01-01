# frozen_string_literal: true

require 'legion/extensions/validator/helpers/project_measurement'

module Legion
  module Extensions
    module Validator
      module Runners
        module Project
          include Legion::Extensions::Helpers::Lex
          extend Legion::Extensions::Definitions

          definition :measure,
                     desc: 'Measure supplied immutable native project reports without executing their project',
                     inputs: {
                       scope_ref: { type: :string, required: true }, operation_id: { type: :string, required: true },
                       input_ref: { type: :string, required: true }, input_digest: { type: :string, required: true }
                     },
                     outputs: {
                       success: { type: :boolean }, status: { type: :string }, outcome: { type: :string },
                       scope_ref: { type: :string }, operation_id: { type: :string }, input_ref: { type: :string }, input_digest: { type: :string },
                       measurement_ref: { type: :string }, measurement_digest: { type: :string }, measurement_outcome: { type: :string },
                       effect: { type: :hash },
                       next: { type: :hash }, reason: { type: :string }
                     },
                     remote_invocable: true, mcp_exposed: false, idempotent: true

          def measure(scope_ref:, operation_id:, input_ref:, input_digest:, **)
            Legion::Extensions::Validator::Helpers::ProjectMeasurement.new(
              scope_ref: scope_ref, operation_id: operation_id, input_ref: input_ref, input_digest: input_digest
            ).call
          end
        end
      end
    end
  end
end
