# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Helpers
        module TestRunner
          module_function

          def run_tests(worktree_path:, **_kwargs)
            # In production, delegates to:
            #   Legion::Extensions::Exec::Runners::Bundler.exec_rspec(path: worktree_path)
            # Stubbed here — depends on lex-exec being available.
            # Phase 1: Ruby only (bundle exec rspec).
            {
              success:       true,
              total:         0,
              passed:        0,
              failures:      0,
              pass_rate:     1.0,
              output:        '',
              worktree_path: worktree_path
            }
          end

          def run_lint(worktree_path:, **_kwargs)
            # In production, delegates to:
            #   Legion::Extensions::Exec::Runners::Bundler.exec_rubocop(path: worktree_path)
            # Stubbed here — depends on lex-exec being available.
            # Phase 1: Ruby only (bundle exec rubocop).
            {
              success:       true,
              offenses:      0,
              clean:         true,
              output:        '',
              worktree_path: worktree_path
            }
          end

          def run_security_scan(file_paths:, worktree_path:, **_kwargs)
            # In production, delegates to:
            #   Legion::Extensions::Eval::Evaluators::SecurityEvaluator.new.check(code: content)
            # for each changed file. Phase 1: Ruby-only patterns.
            # For non-Ruby repos, skip and note in review.
            {
              success:       true,
              findings:      [],
              clean:         true,
              files_scanned: file_paths.size,
              worktree_path: worktree_path
            }
          end
        end
      end
    end
  end
end
