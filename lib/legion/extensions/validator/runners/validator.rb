# frozen_string_literal: true

require 'time'
require 'legion/json/helper'
require 'legion/extensions/validator/helpers/local_routes'

module Legion
  module Extensions
    module Validator
      module Runners
        module Validator
          include Legion::JSON::Helper
          include Legion::Logging::Helper
          extend self
          extend Legion::Extensions::Validator::Helpers::LocalRoutes

          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

            definition :validate,
                       desc:             'Measure validation checks for a configured local Ruby project',
                       remote_invocable: false,
                       mcp_exposed:      false,
                       inputs:           { work_item: { type: :hash }, results: { type: %i[hash string] }, args: { type: :hash } },
                       outputs:          { success: { type: :boolean }, work_item: { type: :hash }, status: { type: :string } }
          end

          def validate(results: nil, work_item: nil, args: nil, **)
            results = json_load(results) if results.is_a?(String)
            work_item ||= results&.dig(:work_item) || args&.dig(:work_item)
            raise ArgumentError, "work_item is nil in #{__method__}" if work_item.nil?

            log.info "[fleet:validator] action=validate_start work_item_id=#{work_item[:work_item_id]}"
            started_at = Time.now.utc.iso8601
            configuration = work_item.fetch(:config, {})
            config = configuration.fetch(:validation, {}) if configuration.is_a?(Hash)
            review = evaluate(work_item: work_item, config: config)
            pipeline = work_item[:pipeline] || {}
            feedback_history = Array(pipeline[:feedback_history])
            feedback_history += [{ verdict: 'rejected', issues: review[:merged_feedback], round: pipeline[:attempt] || 0 }] if review[:status] == :failed

            stage = review[:success] ? 'shipping' : 'validated'
            log.info "[fleet:validator] action=validate_complete work_item_id=#{work_item[:work_item_id]} verdict=#{review[:verdict]} " \
                     "stage=#{stage} status=#{review[:status]} score=#{review.dig(:score, :aggregate)}"
            updated = pipeline.merge(stage: stage, review_result: review, feedback_history: feedback_history,
                                     trace: Array(pipeline[:trace]) + [build_trace_entry(started_at: started_at)])
            # A measured rejection still has to reach feedback. Missing evidence
            # must neither start that chain nor credit a completed validation.
            result = { success: true, work_item: work_item.merge(pipeline: updated) }
            result[:status] = 'task.skipped' if review[:status] == :unassessed
            result
          end

          private

          def evaluate(work_item:, config:)
            reason = unavailable_reason(work_item: work_item, config: config)
            if reason
              return Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: { success: false, error: reason })
                                                                        .merge(skip_reason: reason.to_s.tr('_', ' '))
            end

            path = Legion::Extensions::Validator::Helpers::TestRunner.project_path(repo: work_item[:repo])
            report = Legion::Extensions::Validator::Helpers::TestRunner.verify_project(worktree_path: path)
            return Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: report) unless report[:success] == true

            files = work_item.dig(:pipeline, :changes)
            scan = Legion::Extensions::Validator::Helpers::TestRunner.run_security_scan(worktree_path: path, file_paths: files) if config[:security_scan]
            if config[:adversarial_review]
              diff = Legion::Extensions::Validator::Helpers::TestRunner.review_diff(worktree_path: path, file_paths: files)
              count = work_item.dig(:config, :implementation, :validators) || 1
              review = Legion::Extensions::Validator::Helpers::ReviewOrchestrator.review(work_item: work_item, diff: diff, k: count)
            end
            Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: report, security: scan, review: review)
          end

          def unavailable_reason(work_item:, config:)
            return :invalid_validation_config unless config.is_a?(Hash)
            return :invalid_validation_config unless config.slice(:security_scan, :adversarial_review).values.all? { |flag| [true, false].include?(flag) }
            return :validation_disabled unless config.fetch(:enabled, true) == true
            return :checks_disabled unless config.fetch(:run_tests, true) == true && config.fetch(:run_lint, true) == true

            # Local project evidence cannot prove a PR head or the state of external review threads.
            :pr_verification_unavailable if work_item.dig(:pipeline, :pr_number)
          end

          def build_trace_entry(started_at:)
            {
              stage: 'validator', node: nil, model: nil, provider: nil,
              started_at: started_at, completed_at: Time.now.utc.iso8601, token_usage: {}
            }
          end
        end
      end
    end
  end
end
