# frozen_string_literal: true

require 'digest'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Validator
      module Helpers
        # Verify the received candidate through its actual native owners. This
        # helper never derives the expected candidate from the selected checkout.
        class CandidateVerification
          include Legion::Logging::Helper

          MINIMUM_EXEC_VERSION = '0.1.26'
          IDENTITY_KEYS = %i[project_ref scope_ref operation_id implementation_ref source_set_digest check_contract_ref check_contract_digest].freeze
          BINDING_KEYS = %i[project_ref scope_ref operation_id implementation_ref source_set_digest manifest check_contract_ref check_contract_digest
                            check_contract].freeze
          SNAPSHOT_KEYS = %i[workspace_path git_dir head base_commit branch base_ancestor].freeze
          CHECKS = %w[rspec rubocop].freeze

          attr_reader :path, :reason

          def initialize(repo:, binding:, base_ref:, **)
            @repo = repo
            @binding = binding
            @base_ref = base_ref
            @path = Legion::Extensions::Validator::Helpers::TestRunner.project_path(repo: repo)
          end

          def call(**)
            log.debug '[validator] action=candidate_measurement_start'
            return unavailable unless current?

            report = Legion::Extensions::Validator::Helpers::TestRunner.verify_project(worktree_path: path, binding: @binding)
            unless verified_report?(report: report)
              @reason = report[:reason] || report[:error] || :candidate_report_unverified if report.is_a?(Hash)
              return unavailable
            end
            return unavailable unless current?

            log.debug '[validator] action=candidate_measurement_complete status=observed'
            report
          end

          def current?(**)
            @reason = :candidate_verification_unsupported
            return false unless native_available?

            @reason = :unapproved_project
            return false unless path && Legion::Extensions::Validator::Helpers::TestRunner.project_path(repo: @repo) == path

            @reason = :invalid_candidate_binding
            return false unless valid_binding?

            return false unless observe_checkout?

            @reason = :source_changed
            return false unless @manifest.unchanged?(directory: path)

            @reason = nil
            true
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :validator_candidate_identity)
            @reason = :candidate_identity_unavailable
            false
          end

          def observe_checkout?
            observed = Legion::Extensions::Exec::Helpers::CheckoutIdentity.capture(
              workspace_path: path, base: @base_ref, expected_head: @binding[:implementation_ref]
            )
            @reason = :candidate_identity_unverified
            return false unless observed.is_a?(Hash)

            @reason = observed[:reason] || :candidate_identity_unverified
            return false unless observed[:success] == true && observed[:workspace_path] == path &&
                                observed[:head] == @binding[:implementation_ref] && observed[:base_commit] == @base_ref

            @reason = :candidate_checkout_dirty
            return false unless observed[:clean] == true

            @reason = :candidate_lineage_unverified
            return false unless observed[:base_ancestor] == true

            snapshot = observed.slice(*SNAPSHOT_KEYS)
            @reason = :candidate_changed
            return false if @snapshot && @snapshot != snapshot

            @snapshot ||= snapshot
            true
          end

          def native_available?
            producer = Gem.loaded_specs['lex-exec']
            producer && producer.version >= Gem::Version.new(MINIMUM_EXEC_VERSION) &&
              defined?(Legion::Extensions::Exec::Helpers::CheckoutIdentity) && defined?(Legion::Extensions::Exec::Helpers::SourceManifest)
          end

          def valid_binding?
            return false unless @binding.is_a?(Hash) && @binding.keys.all?(Symbol) && @binding.keys.sort == BINDING_KEYS.sort
            return false unless IDENTITY_KEYS.all? { |key| @binding[key].is_a?(String) && !@binding[key].empty? }
            return false unless commit_ref?(value: @base_ref) && commit_ref?(value: @binding[:implementation_ref])
            return false unless @binding[:check_contract].is_a?(String) &&
                                ::Digest::SHA256.hexdigest(@binding[:check_contract]) == @binding[:check_contract_digest]

            @manifest = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: @binding[:manifest])
            @manifest.valid_project?(limits: Legion::Extensions::Exec.settings[:isolation]) &&
              @manifest.source_set_digest == @binding[:source_set_digest]
          end

          def commit_ref?(value:, **)
            value.is_a?(String) && value.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/)
          end

          def verified_report?(report:, **)
            Legion::Extensions::Validator::Helpers::TestRunner.bound_report_error(verification: report, binding: @binding, checks: CHECKS).nil?
          end

          def complete_executions?(report:, **)
            Legion::Extensions::Validator::Helpers::TestRunner.complete_executions?(report: report, checks: CHECKS)
          end

          def terminal_check?(execution:, report:, **)
            Legion::Extensions::Validator::Helpers::TestRunner.terminal_check?(execution: execution, report: report)
          end

          def elapsed_known?(value:, **)
            Legion::Extensions::Validator::Helpers::TestRunner.elapsed_known?(value: value)
          end

          def unavailable
            log.warn "[validator] action=candidate_unassessed reason=#{reason || :candidate_report_unverified}"
            { success: false, status: :unassessed, error: reason || :candidate_report_unverified }
          end
        end
      end
    end
  end
end
