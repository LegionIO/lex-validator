# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Runners
        module Validator
          include Legion::Logging::Helper
          extend self

          def validate(results: nil, work_item: nil, args: nil, **)
            results = json_load(results) if results.is_a?(String)
            work_item ||= results&.dig(:work_item) || args&.dig(:work_item)
            raise ArgumentError, "work_item is nil in #{__method__}" if work_item.nil?

            log.info "[fleet:validator] action=validate_start work_item_id=#{work_item[:work_item_id]}"

            started_at = Time.now.utc.iso8601
            validation_config = work_item.dig(:config, :validation) || {}

            if validation_config[:enabled] == false
              log.info "[fleet:validator] action=validate_skipped work_item_id=#{work_item[:work_item_id]} reason=disabled"
              return build_result(work_item: work_item, verdict: 'approved',
                                  score: perfect_score, issues: [], merged_feedback: [],
                                  skip_reason: 'validation disabled', started_at: started_at)
            end

            check_tests_lint_security(work_item: work_item, config: validation_config) => {
              test_result:, lint_result:, security_result:
            }

            log.info "[fleet:validator] action=checks_complete work_item_id=#{work_item[:work_item_id]} " \
                     "tests=#{test_result[:success] ? 'pass' : 'fail'} " \
                     "lint=#{lint_result[:clean] ? 'clean' : 'dirty'} " \
                     "security=#{security_result[:clean] ? 'clean' : 'findings'}"

            early = pr_guard_check(work_item: work_item, started_at: started_at)
            return early if early

            review_result = run_review_if_enabled(work_item: work_item, config: validation_config)
            log.info "[fleet:validator] action=review_complete work_item_id=#{work_item[:work_item_id]} " \
                     "review_verdict=#{review_result[:verdict]}"

            score = build_score(test_result: test_result, lint_result: lint_result,
                                security_result: security_result, review_result: review_result)
            log.info "[fleet:validator] action=quality_gate work_item_id=#{work_item[:work_item_id]} " \
                     "score=#{score[:weighted_total]}"

            threshold = Legion::Settings.dig(:fleet, :validation, :quality_gate_threshold) || 0.8
            verdict = determine_verdict(review_result: review_result, score: score, threshold: threshold)
            log.info "[fleet:validator] action=verdict work_item_id=#{work_item[:work_item_id]} verdict=#{verdict}"

            merged_feedback = collect_feedback(review_result: review_result, test_result: test_result,
                                               lint_result: lint_result, security_result: security_result)

            if verdict == 'approved'
              work_item[:pipeline][:stage] = 'shipping'
              log.info "[fleet:validator] action=validate_complete work_item_id=#{work_item[:work_item_id]} verdict=approved stage=shipping"
            else
              log.info "[fleet:validator] action=validate_complete work_item_id=#{work_item[:work_item_id]} verdict=#{verdict} stage=validated"
            end

            build_result(work_item: work_item, verdict: verdict, score: score,
                         issues: merged_feedback, merged_feedback: merged_feedback, started_at: started_at)
          end

          private

          def check_tests_lint_security(work_item:, config:)
            {
              test_result:     run_tests_if_enabled(work_item: work_item, config: config),
              lint_result:     run_lint_if_enabled(work_item: work_item, config: config),
              security_result: run_security_if_enabled(work_item: work_item, config: config)
            }
          end

          def pr_guard_check(work_item:, started_at:)
            zero_score = Helpers::QualityGate.score(completeness: 0.0, correctness: 0.0,
                                                    quality: 0.0, security: 0.0)
            comment_result = check_pr_review_comments(work_item: work_item)
            if comment_result[:unresolved_external].any?
              msgs = comment_result[:unresolved_external].map { |c| c[:body] }
              return build_result(work_item: work_item, verdict: 'rejected', score: zero_score,
                                  issues: msgs, merged_feedback: msgs, started_at: started_at)
            end

            return if verify_pr_head_sha(work_item: work_item)

            stale_msg = 'Stale diff: PR head SHA does not match developer push'
            build_result(work_item: work_item, verdict: 'rejected', score: zero_score,
                         issues: [stale_msg], merged_feedback: [stale_msg], started_at: started_at)
          end

          def run_tests_if_enabled(work_item:, config:)
            return { success: true, pass_rate: 1.0, total: 0, failures: 0 } unless config[:run_tests]

            worktree = cache_get("fleet:worktree:#{work_item[:work_item_id]}") || '/tmp'
            Helpers::TestRunner.run_tests(worktree_path: worktree)
          end

          def run_lint_if_enabled(work_item:, config:)
            return { success: true, offenses: 0, clean: true } unless config[:run_lint]

            worktree = cache_get("fleet:worktree:#{work_item[:work_item_id]}") || '/tmp'
            Helpers::TestRunner.run_lint(worktree_path: worktree)
          end

          def run_security_if_enabled(work_item:, config:)
            return { success: true, findings: [], clean: true } unless config[:security_scan]

            file_paths = Array(work_item.dig(:pipeline, :changes))
            worktree = cache_get("fleet:worktree:#{work_item[:work_item_id]}") || '/tmp'
            Helpers::TestRunner.run_security_scan(file_paths: file_paths, worktree_path: worktree)
          end

          def check_pr_review_comments(work_item:) # rubocop:disable Lint/UnusedMethodArgument
            # In production, fetches via lex-github. Stubbed pending WS-02.
            { unresolved_external: [] }
          end

          def verify_pr_head_sha(work_item:) # rubocop:disable Lint/UnusedMethodArgument
            # In production, polls list_pull_request_commits. Stubbed pending WS-02.
            true
          end

          def run_review_if_enabled(work_item:, config:)
            return { verdict: 'approved', reviews: [], merged_feedback: [] } unless config[:adversarial_review]

            k = work_item.dig(:config, :implementation, :validators) || 1
            diff = fetch_diff(work_item: work_item)
            Helpers::ReviewOrchestrator.review(work_item: work_item, diff: diff, k: k)
          end

          def fetch_diff(work_item:) # rubocop:disable Lint/UnusedMethodArgument
            # In production, calls list_pull_request_files. Stubbed pending WS-02.
            ''
          end

          def cache_get(key)
            Legion::Cache.get(key) # rubocop:disable Legion/HelperMigration/DirectCache
          end

          def json_load(str)
            Legion::JSON.load(str) # rubocop:disable Legion/HelperMigration/DirectJson
          end

          def build_score(test_result:, lint_result:, security_result:, review_result:)
            completeness = test_result[:pass_rate]
            # security_result[:clean] is intentionally counted in both `correctness` and `security` dimensions.
            # A security finding halves correctness (0.35 weight) AND zeros out security (0.10 weight),
            # creating a strong "fail closed" signal. This is intentional design.
            correctness  = lint_result[:clean] && security_result[:clean] ? 1.0 : 0.5
            quality      = review_result[:verdict] == 'approved' ? 1.0 : 0.3
            security     = security_result[:clean] ? 1.0 : 0.0

            Helpers::QualityGate.score(
              completeness: completeness,
              correctness:  correctness,
              quality:      quality,
              security:     security
            )
          end

          def determine_verdict(review_result:, score:, threshold:)
            return 'rejected' if review_result[:verdict] == 'rejected'
            return 'approved' if Helpers::QualityGate.passing?(score: score, threshold: threshold)

            'rejected'
          end

          def collect_feedback(review_result:, test_result:, lint_result:, security_result:)
            feedback = Array(review_result[:merged_feedback])
            feedback << 'Tests failing' if test_result[:failures].positive?
            feedback << "Lint offenses: #{lint_result[:offenses]}" if lint_result[:offenses].positive?
            feedback << "Security findings: #{security_result[:findings].size}" unless security_result[:clean]
            feedback
          end

          def build_result(work_item:, verdict:, score:, issues:, merged_feedback:,
                           started_at:, skip_reason: nil)
            review_result = { verdict: verdict, score: score, issues: issues,
                              merged_feedback: merged_feedback }
            review_result[:skip_reason] = skip_reason if skip_reason

            feedback_history = work_item.dig(:pipeline, :feedback_history) || []
            if verdict == 'rejected'
              feedback_history += [{
                verdict: verdict,
                issues:  merged_feedback,
                round:   work_item.dig(:pipeline, :attempt) || 0
              }]
            end

            work_item = work_item.merge(
              pipeline: work_item[:pipeline].merge(
                stage:            'validated',
                review_result:    review_result,
                feedback_history: feedback_history,
                trace:            work_item[:pipeline][:trace] + [build_trace_entry(started_at: started_at)]
              )
            )

            { success: true, work_item: work_item }
          end

          def perfect_score
            Helpers::QualityGate.score(
              completeness: 1.0,
              correctness:  1.0,
              quality:      1.0,
              security:     1.0
            )
          end

          def build_trace_entry(started_at: Time.now.utc.iso8601)
            {
              stage:        'validator',
              node:         Legion::Settings[:client][:name],
              model:        nil,
              provider:     nil,
              started_at:   started_at,
              completed_at: Time.now.utc.iso8601,
              token_usage:  {}
            }
          end
        end
      end
    end
  end
end
