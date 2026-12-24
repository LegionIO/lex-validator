# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Helpers
        # Only retain counts and exit status from Exec. Do not publish process output or paths.
        module Checks
          extend self

          def rspec(report:, **)
            case report
            in { parsed: { examples: Integer => total, failures: Integer => failures, pending: Integer => pending,
                           errors_outside_of_examples: Integer => errors, passed: true | false } => parsed }
              return unavailable(report: report) if [total, failures, pending, errors].any?(&:negative?) || failures + pending > total

              counts = parsed.slice(:examples, :failures, :pending, :errors_outside_of_examples, :passed)
              passed = total - failures - pending
              return unavailable(report: report, parsed: counts, error: :no_executed_examples) if total == pending && errors.zero?

              clean = failures.zero? && errors.zero? && passed.positive? && parsed[:passed]
              checked(report: report, parsed: counts, clean: clean)
            else
              unavailable(report: report)
            end
          end

          def rubocop(report:, **)
            case report
            in { parsed: { files: Integer => files, offenses: Integer => offenses, clean: true | false } => parsed }
              return unavailable(report: report) if files.negative? || offenses.negative?

              counts = parsed.slice(:files, :offenses, :clean)
              return unavailable(report: report, parsed: counts, error: :no_inspected_files) if files.zero?

              checked(report: report, parsed: counts, clean: offenses.zero? && parsed[:clean])
            else
              unavailable(report: report)
            end
          end

          def interrupted?(report:, **)
            report.values_at(:skipped, :skip_reason, :timeout, :truncated).any?
          end

          def valid_review?(parsed:, **)
            case parsed
            in { verdict: 'approve' | 'reject', confidence: Numeric => confidence, issues: Array => issues, summary: String }
              confidence.real? && confidence.finite? && confidence.between?(0, 1) && issues.all?(String) &&
                (parsed[:verdict] == 'reject' || issues.empty?) && parsed[:error].nil? && !interrupted?(report: parsed)
            else
              false
            end
          end

          def pass_rate(check:, **)
            return if check[:status] == :unassessed

            counts = check.fetch(:parsed)
            return 0.0 if counts[:errors_outside_of_examples].positive? || counts[:examples].zero?

            passed = counts[:examples] - counts[:failures] - counts[:pending]
            passed.fdiv(counts[:examples])
          end

          private

          def checked(report:, parsed:, clean:)
            incomplete = interrupted?(report: report) || ![nil, :unverified_checks].include?(report[:error])
            return unavailable(report: report, parsed: parsed) if incomplete
            return unavailable(report: report, parsed: parsed) unless report[:exit_code].is_a?(Integer) && [true, false].include?(report[:success])

            return unavailable(report: report, parsed: parsed) if clean && report[:exit_code].zero? && (!report[:success] || report[:error])

            ok = clean && report[:success] && report[:exit_code].zero? && report[:error].nil?
            { success: ok, status: ok ? :passed : :failed, exit_code: report[:exit_code], parsed: parsed }
          end

          def unavailable(report:, parsed: nil, error: :invalid_report)
            data = report.is_a?(Hash) ? report : {}
            error = :not_run if report.nil?
            error = data[:error] if data[:error].is_a?(Symbol) && error == :invalid_report
            exit_code = data[:exit_code] if data[:exit_code].is_a?(Integer)
            { success: false, status: :unassessed, error: error, exit_code: exit_code, parsed: parsed }.compact
          end
        end
      end
    end
  end
end
