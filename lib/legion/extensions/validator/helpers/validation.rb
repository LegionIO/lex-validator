# frozen_string_literal: true

require 'time'
require 'faraday'
require 'legion/json/helper'
require 'legion/extensions/validator/helpers/candidate_verification'

module Legion
  module Extensions
    module Validator
      module Helpers
        # Owns validation orchestration outside the framework's routed runners.
        module Validation
          include Legion::JSON::Helper
          include Legion::Logging::Helper
          extend self

          def validate(results: nil, work_item: nil, args: nil, **)
            results = json_load(results) if results.is_a?(String)
            work_item ||= results&.dig(:work_item) || args&.dig(:work_item)
            raise ArgumentError, "work_item is nil in #{__method__}" if work_item.nil?

            log.info "[fleet:validator] action=validate_start work_item_id=#{work_item[:work_item_id]}"
            started_at = Time.now.utc.iso8601
            configuration = work_item.fetch(:config, {})
            config = configuration.fetch(:validation, {}) if configuration.is_a?(Hash)
            review = evaluate(work_item: work_item, config: config)
            log.warn "[validator] action=validation_failed score=#{review.dig(:score, :aggregate)}" if review[:status] == :failed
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

          def evaluate(work_item:, config:, **)
            reason = unavailable_reason(work_item: work_item, config: config)
            if reason
              log.warn "[validator] action=validation_unassessed reason=#{reason}"
              return Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: { success: false, error: reason })
                                                                        .merge(skip_reason: reason.to_s.tr('_', ' '))
            end

            candidate = Legion::Extensions::Validator::Helpers::CandidateVerification.new(
              repo: work_item[:repo], binding: work_item[:verification_binding], base_ref: work_item[:base_ref]
            )
            measured = measure_project(work_item: work_item, config: config, candidate: candidate)
            return measured if measured[:status] == :unassessed

            return withhold(measured: measured, reason: candidate.reason || :candidate_changed) unless candidate.current?
            return measured unless measured[:status] == :passed && work_item.dig(:pipeline, :pr_number)

            evaluate_pr(work_item: work_item, candidate: candidate, measured: measured)
          end

          def measure_project(work_item:, config:, candidate:, **)
            path = candidate.path
            report = candidate.call
            return Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: report) unless report[:success] == true

            files = work_item.dig(:pipeline, :changes)
            scan = Legion::Extensions::Validator::Helpers::TestRunner.run_security_scan(worktree_path: path, file_paths: files) if config[:security_scan]
            if config[:adversarial_review]
              diff = Legion::Extensions::Validator::Helpers::TestRunner.review_diff(
                worktree_path: path, file_paths: files, base_ref: work_item[:base_ref],
                implementation_ref: work_item[:verification_binding][:implementation_ref]
              )
              count = work_item.dig(:config, :implementation, :validators) || 1
              review = Legion::Extensions::Validator::Helpers::ReviewOrchestrator.review(work_item: work_item, diff: diff, k: count)
            end
            measured = Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: report, security: scan, review: review)
            measured[:verification] =
              report.slice(:schema_version, *Legion::Extensions::Validator::Helpers::CandidateVerification::IDENTITY_KEYS, :report_digest)
            measured
          end

          def evaluate_pr(work_item:, candidate:, measured:, **)
            evidence = pull_request_evidence(work_item: work_item)
            return withhold(measured: measured, reason: candidate.reason || :candidate_changed, evidence: evidence) unless candidate.current?

            unless complete_pr_evidence?(evidence: evidence, work_item: work_item)
              reason = evidence.is_a?(Hash) ? evidence[:reason] : :invalid_pr_evidence
              return withhold(measured: measured, reason: reason || :pr_verification_unavailable, evidence: evidence)
            end

            log.debug "[validator] action=pr_evidence_complete threads=#{evidence[:review_threads].size}"
            if evidence[:review_threads].any? { |thread| thread[:resolved] != true }
              log.warn '[validator] action=pr_feedback_unresolved'
              issues = measured[:issues] + ['PR has unresolved review feedback']
              return measured.merge(success: false, status: :failed, verdict: 'rejected', issues: issues, merged_feedback: issues.uniq,
                                    project_measurement: measured.except(:success, :verdict), pr_evidence: evidence)
            end
            measured.merge(project_measurement: measured.except(:success, :verdict), pr_evidence: evidence)
          end

          def withhold(measured:, reason:, evidence: nil, **)
            log.warn "[validator] action=validation_withheld reason=#{reason}"
            issues = measured[:issues] + [reason.to_s.tr('_', ' ')]
            measured.merge(success: false, status: :unassessed, verdict: 'rejected', score: measured[:score].merge(aggregate: nil),
                           issues: issues, merged_feedback: issues.uniq, skip_reason: reason.to_s.tr('_', ' '),
                           project_measurement: measured.except(:success, :verdict), pr_evidence: evidence).compact
          end

          def pull_request_evidence(work_item:, **)
            return { success: false, complete: false, reason: :pr_verification_unavailable } unless defined?(Legion::Extensions::Github::Client)

            client = Legion::Extensions::Github::Client.new
            # Optional GitHub clients before the evidence API cannot qualify PR guards.
            return { success: false, complete: false, reason: :pr_verification_unavailable } unless client.respond_to?(:pull_request_evidence)

            head = work_item[:verification_binding][:implementation_ref]
            return { success: false, complete: false, reason: :unsupported_pr_identity } unless head.is_a?(String) && head.match?(/\A[0-9a-f]{40}\z/)

            number = work_item.dig(:pipeline, :pr_number)
            return { success: false, complete: false, reason: :invalid_pr_reference } unless number.is_a?(Integer) && number.positive?

            scope_error = pr_source_error(work_item: work_item, client: client)
            return { success: false, complete: false, reason: scope_error } if scope_error

            log.debug '[validator] action=pr_evidence_start provider=github_public'
            client.pull_request_evidence(owner: work_item.dig(:repo, :owner), repo: work_item.dig(:repo, :name), pull_number: number,
                                         expected_head_sha: work_item[:verification_binding][:implementation_ref])
          rescue ::Faraday::Error => e
            handle_exception(e, level: :warn, operation: :validator_pr_evidence)
            { success: false, complete: false, reason: :pr_verification_unavailable }
          end

          def pr_source_error(work_item:, client:, **)
            source_url = work_item[:repo_url]
            return :pr_source_missing unless source_url.is_a?(String) && !source_url.empty?

            source = Legion::Extensions::Exec::Helpers::CheckoutIdentity.repository_identity(url: source_url, path_case_sensitive: false)
            return :unsupported_pr_source unless public_github_source?(source: source)
            return :unsupported_pr_source if source[:transport] == 'https' && source_url.include?('@')

            repository = "#{work_item.dig(:repo, :owner)}/#{work_item.dig(:repo, :name)}".downcase(:fold)
            return :pr_repository_mismatch unless source[:repository_path] == repository
            return :pr_provider_unavailable unless %w[https://api.github.com https://api.github.com/].include?(client.opts[:api_url])

            destinations = [source.merge(transport: 'https', port: 443, ssh_user: nil),
                            source.merge(transport: 'ssh', port: 22, ssh_user: 'git')]
            observed = Legion::Extensions::Exec::Helpers::CheckoutIdentity.push_remote(
              workspace_path: Legion::Extensions::Validator::Helpers::TestRunner.project_path(repo: work_item[:repo]),
              expected_head: work_item[:verification_binding][:implementation_ref], destinations: destinations, path_case_sensitive: false
            )
            observed[:reason] || :pr_repository_mismatch unless observed[:success] == true
          end

          def public_github_source?(source:, **)
            return false unless source[:success] == true && source[:host] == 'github.com'

            (source[:transport] == 'https' && source[:port] == 443) ||
              (source[:transport] == 'ssh' && source[:port] == 22 && source[:ssh_user] == 'git')
          end

          def complete_pr_evidence?(evidence:, work_item:, **)
            booleans = [true, false]
            evidence.is_a?(Hash) && evidence[:success] == true && evidence[:complete] == true &&
              evidence[:head_sha] == work_item[:verification_binding][:implementation_ref] &&
              evidence[:pull_number] == work_item.dig(:pipeline, :pr_number) &&
              evidence[:repository].is_a?(String) && evidence[:repository].casecmp?("#{work_item.dig(:repo, :owner)}/#{work_item.dig(:repo, :name)}") &&
              evidence[:review_threads].is_a?(Array) && evidence[:review_threads].all? do |thread|
                thread.is_a?(Hash) && booleans.include?(thread[:resolved]) && booleans.include?(thread[:outdated])
              end
          end

          def unavailable_reason(work_item:, config:, **)
            return :invalid_validation_config unless config.is_a?(Hash)
            return :invalid_validation_config unless config.slice(:security_scan, :adversarial_review).values.all? { |flag| [true, false].include?(flag) }
            return :validation_disabled unless config.fetch(:enabled, true) == true
            return :checks_disabled unless config.fetch(:run_tests, true) == true && config.fetch(:run_lint, true) == true

            return :candidate_binding_required unless work_item[:verification_binding].is_a?(Hash)

            :candidate_baseline_required unless work_item[:base_ref].is_a?(String) && !work_item[:base_ref].empty?
          end

          def build_trace_entry(started_at:, **)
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
