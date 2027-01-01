# frozen_string_literal: true

require 'digest'
require 'legion/json/helper'
require 'legion/extensions/validator'
require 'legion/extensions/validator/helpers/checks'

module Legion
  module Extensions
    module Validator
      module Helpers
        module TestRunner
          extend Legion::JSON::Helper
          extend Legion::Settings::Helper
          extend Legion::Logging::Helper
          extend self

          REPORT_IDENTITY_KEYS = %i[project_ref scope_ref operation_id implementation_ref source_set_digest check_contract_ref check_contract_digest].freeze
          REPORT_CHECKS = %w[rspec rubocop].freeze

          def verify_report(verification:, expected:, **)
            return report_unassessed(error: :invalid_expectations) unless expected.is_a?(Hash)
            return report_unassessed(error: :unsupported_adapter) unless [nil, 'ruby'].include?(expected[:adapter])

            error = report_material_error(verification: verification, expected: expected)
            error ||= bound_report_error(verification: verification, binding: expected, checks: expected[:checks])
            error ||= report_expectation_error(verification: verification, expected: expected)
            return report_unassessed(error: error) if error

            translated = translated_report(verification: verification)
            checks = [Legion::Extensions::Validator::Helpers::Checks.rspec(report: translated[:rspec]),
                      Legion::Extensions::Validator::Helpers::Checks.rubocop(report: translated[:rubocop])]
            return report_unassessed(error: :incomplete_report) if checks.any? { |check| check[:status] == :unassessed }

            binding = verification.slice(:schema_version, *REPORT_IDENTITY_KEYS, :report_digest).merge(
              material_digest: expected[:material_digest], check_ids: expected[:checks].dup, execution_refs: expected[:execution_refs].dup
            )
            log.debug '[validator] action=report_verification_complete status=bound checks=2'
            translated.merge(verified_binding: binding, execution_refs: expected[:execution_refs].dup)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :validator_report)
            report_unassessed(error: :invalid_report_material)
          end

          def report_material_error(verification:, expected:, **)
            bytes = expected[:material_bytes]
            return :missing_report_material unless bytes.is_a?(String) && expected[:material_digest].is_a?(String)
            return :material_digest_mismatch unless Digest::SHA256.hexdigest(bytes) == expected[:material_digest]
            return :material_report_mismatch unless json_load(bytes) == verification

            nil
          end

          def report_expectation_error(verification:, expected:, **)
            return :invalid_check_contract unless expected[:checks] == REPORT_CHECKS
            return :report_digest_mismatch unless expected[:report_digest] == verification[:report_digest]

            references = expected[:execution_refs]
            unless references.is_a?(Array) && references.size == REPORT_CHECKS.size && references.uniq == references &&
                   references.all? { |reference| reference.is_a?(String) && !reference.empty? }
              return :invalid_execution_references
            end
            return :execution_identity_mismatch unless verification[:executions].map { |execution| execution[:start_id] } == references

            nil
          end

          def bound_report_error(verification:, binding:, checks: REPORT_CHECKS, **)
            unless verification.is_a?(Hash) && verification[:schema_version] == 2 && [:observed, 'observed'].include?(verification[:status])
              return :invalid_report_schema
            end
            unless binding.is_a?(Hash) && REPORT_IDENTITY_KEYS.all? { |key| binding[key].is_a?(String) && !binding[key].empty? } &&
                   verification.slice(*REPORT_IDENTITY_KEYS) == binding.slice(*REPORT_IDENTITY_KEYS)
              return :report_binding_mismatch
            end
            return :invalid_report_envelope unless verification[:report].is_a?(Hash) && verification.slice(*verification[:report].keys) == verification[:report]
            return :exec_unavailable unless defined?(Legion::Extensions::Exec::Helpers::SourceManifest)

            envelope = verification.slice(:schema_version, *REPORT_IDENTITY_KEYS, :executions, :report)
            unless Legion::Extensions::Exec::Helpers::SourceManifest.checksum?(value: verification[:report_digest]) &&
                   Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: envelope) == verification[:report_digest]
              return :report_digest_mismatch
            end
            return :incomplete_executions unless complete_executions?(report: verification, checks: checks)

            nil
          end

          def complete_executions?(report:, checks: REPORT_CHECKS, **)
            executions = report[:executions]
            return false unless checks == REPORT_CHECKS && executions.is_a?(Array) && executions.size == checks.size && executions.all?(Hash)
            return false unless executions.map { |row| row[:check] } == checks && executions.map { |row| row[:start_id] }.uniq.size == checks.size

            executions.all? { |execution| terminal_check?(execution: execution, report: report[execution[:check].to_sym]) }
          end

          def terminal_check?(execution:, report:, **)
            return false unless report.is_a?(Hash) && report[:parsed].is_a?(Hash)
            return false unless Legion::Extensions::Exec::Helpers::SourceManifest.checksum?(value: report[:report_sha256])
            return false unless elapsed_known?(value: execution[:elapsed_seconds])

            execution[:started] == true && execution[:terminal] == true && execution[:signal].nil? &&
              execution[:start_id].is_a?(String) && !execution[:start_id].empty? &&
              execution[:pid].is_a?(Integer) && execution[:pid].positive? &&
              execution[:exit_code].is_a?(Integer) && execution[:exit_code] == report[:exit_code]
          end

          def elapsed_known?(value:, **)
            value.is_a?(Numeric) && value.real? && value.finite? && value >= 0
          end

          def translated_report(verification:, **)
            translated = verification.merge(status: :observed)
            %i[rspec rubocop].each do |check|
              translated[check] = verification[check].dup
              translated[check][:error] = :unverified_checks if translated[check][:error] == 'unverified_checks'
            end
            translated[:error] = :unverified_checks if translated[:error] == 'unverified_checks'
            translated[:report] = translated.slice(*verification[:report].keys)
            translated
          end

          def report_unassessed(error:, **)
            log.warn "[validator] action=report_unassessed reason=#{error}"
            { success: false, status: :unassessed, error: error }
          end

          def project_path(repo:, **)
            return unless repo.is_a?(Hash) && repo[:name].is_a?(String)

            segments = [repo[:owner], repo[:name]].compact
            return unless segments.all? { |part| part.is_a?(String) && part.match?(/\A[\w.-]+\z/) }

            projects = settings[:projects]
            key = segments.join('/')
            path = projects[key.to_sym] || projects[key]
            path if approved?(path)
          end

          def verify_project(worktree_path:, binding: nil, **)
            log.debug "[validator] action=project_verification_start bound=#{!binding.nil?}"
            return { success: false, error: :unapproved_project } unless approved?(worktree_path)

            # Optional lex-exec 0.1.11+ supplies a bounded, local-only frozen-bundle check.
            unless defined?(Legion::Extensions::Exec::Runners::Bundler) && Legion::Extensions::Exec::Runners::Bundler.respond_to?(:verify_project)
              return { success: false, error: :exec_unavailable }
            end

            return { success: false, error: :invalid_binding } unless binding.nil? || binding.is_a?(Hash)
            if !binding.nil? && (!Gem.loaded_specs['lex-exec'] || Gem.loaded_specs['lex-exec'].version < Gem::Version.new('0.1.25'))
              return { success: false, error: :bound_verification_unsupported }
            end

            result = if binding.nil?
                       Legion::Extensions::Exec::Runners::Bundler.verify_project(path: worktree_path)
                     else
                       Legion::Extensions::Exec::Runners::Bundler.verify_project(path: worktree_path, binding: binding)
                     end
            log.debug "[validator] action=project_verification_complete report_received=#{result.is_a?(Hash)}"
            result.is_a?(Hash) ? result : { success: false, error: :invalid_report }
          end

          def run_tests(worktree_path:, **)
            result = verify_project(worktree_path: worktree_path)
            check = Legion::Extensions::Validator::Helpers::Checks.rspec(report: result[:rspec])
            counts = check[:parsed] || {}
            passed = counts[:examples] - counts[:pending] - counts[:failures] if check[:parsed]
            check.merge(total: counts[:examples], passed: passed, failures: counts[:failures],
                        pass_rate: Legion::Extensions::Validator::Helpers::Checks.pass_rate(check: check),
                        output: nil, worktree_path: worktree_path)
          end

          def run_lint(worktree_path:, **)
            result = verify_project(worktree_path: worktree_path)
            check = Legion::Extensions::Validator::Helpers::Checks.rubocop(report: result[:rubocop])
            check.merge(offenses: check.dig(:parsed, :offenses), clean: check[:success], output: nil, worktree_path: worktree_path)
          end

          def run_security_scan(file_paths:, worktree_path:, **)
            unavailable = { success: false, status: :unassessed, findings: [], clean: false, files_scanned: 0 }
            return unavailable.merge(error: :invalid_files) unless valid_files?(worktree_path: worktree_path, file_paths: file_paths)
            return unavailable.merge(error: :evaluator_unavailable) unless defined?(Legion::Extensions::Eval::Evaluators::SecurityEvaluator)

            evaluator = Legion::Extensions::Eval::Evaluators::SecurityEvaluator.new
            findings = file_paths.uniq.flat_map do |file|
              code = File.binread(File.join(worktree_path, file), settings[:max_file_bytes] + 1)
              return unavailable.merge(error: :invalid_files) if code.bytesize > settings[:max_file_bytes] || code.empty?

              result = evaluator.check(code: code)
              return unavailable.merge(error: :invalid_scan) unless valid_scan?(result)

              result[:flagged].map { |finding| { path: file, line: finding[:line], pattern: finding[:pattern] } }
            end
            clean = findings.empty?
            log.debug "[validator] action=security_scan_complete files=#{file_paths.uniq.size} findings=#{findings.size}"
            { success: clean, status: clean ? :passed : :failed, findings: findings, clean: clean, files_scanned: file_paths.uniq.size }
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :validator_scan)
            unavailable.merge(error: :unreadable_file)
          end

          def review_diff(worktree_path:, file_paths:, base_ref: nil, implementation_ref: nil, **)
            return unless valid_files?(worktree_path: worktree_path, file_paths: file_paths)
            return unless defined?(Legion::Extensions::Exec::Runners::Git)

            ref = 'HEAD'
            unless base_ref.nil? && implementation_ref.nil?
              refs = [base_ref, implementation_ref]
              return unless refs.all? { |value| value.is_a?(String) && value.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/) }

              ref = "#{base_ref}..#{implementation_ref}"
            end
            result = Legion::Extensions::Exec::Runners::Git.diff(path: worktree_path, files: file_paths, ref: ref)
            return unless result.is_a?(Hash) && result[:success] == true && result[:truncated] == false && result[:stdout].is_a?(String)

            log.debug "[validator] action=review_diff_complete bound=#{!base_ref.nil?} bytes=#{result[:stdout].bytesize}"
            result[:stdout] unless result[:stdout].strip.empty?
          end

          def approved?(path)
            path.is_a?(String) && !path.include?("\0") && File.absolute_path?(path) && settings[:projects].value?(path) &&
              File.directory?(path) && File.realpath(path) == path
          rescue SystemCallError => e
            handle_exception(e, level: :warn, operation: :validator_project)
            false
          end

          def valid_files?(worktree_path:, file_paths:, **)
            return false unless approved?(worktree_path) && file_paths.is_a?(Array) && file_paths.size.between?(1, settings[:max_files])

            file_paths.all? do |file|
              next false unless file.is_a?(String) && file.match?(%r{\A[\w./-]+\.(?:rb|rake|gemspec)\z})
              next false if file.start_with?('/') || file.split('/').intersect?(%w[. ..])

              path = File.join(worktree_path, file)
              File.file?(path) && File.realpath(path) == path && File.size(path) <= settings[:max_file_bytes]
            end
          rescue SystemCallError => e
            handle_exception(e, level: :warn, operation: :validator_files)
            false
          end

          def valid_scan?(result)
            result.is_a?(Hash) && result[:flagged].is_a?(Array) && result[:passed] == result[:flagged].empty? &&
              result[:flagged].all? { |finding| finding.is_a?(Hash) && finding[:line].is_a?(Integer) && finding[:pattern].is_a?(Symbol) }
          end
        end
      end
    end
  end
end
