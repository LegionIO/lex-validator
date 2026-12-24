# frozen_string_literal: true

require 'legion/extensions/validator/settings'
require 'legion/extensions/validator/helpers/checks'

module Legion
  module Extensions
    module Validator
      module Helpers
        module QualityGate
          extend Legion::Settings::Helper
          extend self

          # Trusted in-process consumers may reuse the exact result of Exec.verify_project.
          # The public runner always obtains a fresh report itself.
          def measure(verification:, security: nil, review: nil, **)
            verification = {} unless verification.is_a?(Hash)
            checks = {
              rspec:   Legion::Extensions::Validator::Helpers::Checks.rspec(report: verification[:rspec]),
              rubocop: Legion::Extensions::Validator::Helpers::Checks.rubocop(report: verification[:rubocop])
            }
            checks[:security] = checked_scan(security) unless security.nil?
            checks[:review] = checked_review(review) unless review.nil?

            dimensions = {
              completeness: Legion::Extensions::Validator::Helpers::Checks.pass_rate(check: checks[:rspec]),
              correctness:  binary_score(checks[:rubocop]),
              quality:      binary_score(checks[:review]),
              security:     binary_score(checks[:security])
            }
            scores = score(**dimensions)
            issues = feedback(checks: checks, verification: verification)
            status = outcome(checks: checks, verification: verification, scores: scores)
            scores[:aggregate] = nil if status == :unassessed
            issues << 'Quality score below threshold' if status == :failed && issues.empty?
            approved = status == :passed
            {
              success: approved, status: status, verdict: approved ? 'approved' : 'rejected',
              checks: checks, score: scores, measured_dimensions: dimensions.compact.keys,
              issues: issues, merged_feedback: issues.uniq
            }
          end

          def score(completeness:, correctness:, quality:, security:, **)
            values = { completeness: completeness, correctness: correctness, quality: quality, security: security }
            aggregate = weighted_score(values: values)

            # Preserve the compact score except where it would change the decision.
            display = aggregate&.round(3)
            threshold = settings[:quality_gate_threshold]
            display = aggregate if aggregate && (aggregate >= threshold) != (display >= threshold)
            values.merge(aggregate: display)
          end

          def passing?(score:, threshold: nil, **)
            aggregate = score[:aggregate]
            return false unless aggregate.is_a?(Numeric)

            # A caller may compare the same score against a different cutoff.
            if threshold && (score in { completeness: Numeric | nil, correctness: Numeric | nil, quality: Numeric | nil, security: Numeric | nil })
              original = weighted_score(values: score.slice(:completeness, :correctness, :quality, :security))
              aggregate = original if original&.round(3) == aggregate
            end
            aggregate >= (threshold || settings[:quality_gate_threshold])
          end

          private

          def weighted_score(values:)
            active = values.compact
            weights = settings[:quality_weights].slice(*active.keys).transform_values(&:rationalize)
            total = weights.values.sum
            weighted = active.sum { |key, value| value.rationalize * weights.fetch(key) }
            weighted.fdiv(total) if total.positive?
          end

          def checked_scan(scan)
            case scan
            in { status: :unassessed, success: false }
              scan.slice(:success, :status, :error)
            in { status: :passed | :failed, success: true | false, files_scanned: Integer => count, findings: Array => findings, clean: true | false }
              expected = findings.empty? ? :passed : :failed
              if complete?(scan) && count.positive? && scan[:status] == expected && scan[:clean] == findings.empty? && scan[:success] == findings.empty?
                return scan.slice(:success, :status, :files_scanned, :clean, :findings)
              end

              { success: false, status: :unassessed, error: :invalid_scan }
            else
              { success: false, status: :unassessed, error: :invalid_scan }
            end
          end

          def checked_review(review)
            case review
            in { status: :unassessed, success: false }
              review.slice(:success, :status, :error, :merged_feedback)
            in { status: :passed | :failed, success: true | false, reviews: Array => reviews }
              valid = complete?(review) && reviews.any? &&
                      reviews.all? { |item| Legion::Extensions::Validator::Helpers::Checks.valid_review?(parsed: item) }
              if valid && consistent?(review: review, approved: reviews.all? { |item| item[:verdict] == 'approve' })
                return review.slice(:success, :status, :merged_feedback).merge(reviewers: reviews.size)
              end

              { success: false, status: :unassessed, error: :invalid_review }
            else
              { success: false, status: :unassessed, error: :invalid_review }
            end
          end

          def consistent?(review:, approved:)
            return false unless review[:success] == approved && review[:status] == (approved ? :passed : :failed)
            return false if review.key?(:verdict) && review[:verdict] != (approved ? 'approved' : 'rejected')

            !approved || (Array(review[:merged_feedback]).empty? && Array(review[:issues]).empty?)
          end

          def binary_score(check)
            return unless check

            case check[:status]
            when :passed then 1.0
            when :failed then 0.0
            end
          end

          def outcome(checks:, verification:, scores:)
            return :failed if checks.values.any? { |check| check[:status] == :failed }
            return :unassessed unless verified?(verification)
            return :unassessed unless checks.values.all? { |check| check[:status] == :passed && check[:success] == true }
            return :unassessed if scores[:aggregate].nil?

            passing?(score: scores) ? :passed : :failed
          end

          def verified?(verification)
            verification[:success] == true && complete?(verification)
          end

          def complete?(check)
            check[:error].nil? && !Legion::Extensions::Validator::Helpers::Checks.interrupted?(report: check)
          end

          def feedback(checks:, verification:)
            issues = []
            unless verified?(verification)
              reason = verification[:error].is_a?(Symbol) ? verification[:error] : :unverified
              issues << "Project verification: #{reason}"
            end
            checks.each do |name, check|
              next if check[:status] == :passed && check[:success] == true

              issues << "#{name}: #{check[:error] || check[:status]}"
              issues.concat(Array(check[:merged_feedback]))
            end
            issues
          end
        end
      end
    end
  end
end
