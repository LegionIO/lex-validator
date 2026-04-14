# frozen_string_literal: true

require 'bundler/setup'
require 'legion/logging'
require 'legion/json'
require 'legion/cache'
require 'legion/crypt'
require 'legion/data'
require 'legion/settings'
require 'legion/transport'

# Stub Legion::Extensions::Helpers::Lex when running standalone
unless defined?(Legion::Extensions::Helpers::Lex)
  module Legion
    module Extensions
      module Helpers
        module Lex
          def self.included(base)
            base.extend(ClassMethods)
          end

          module ClassMethods; end
        end
      end

      module Core; end
    end
  end
end

# Stub Legion::Extensions::Helpers::Task when running standalone
unless defined?(Legion::Extensions::Helpers::Task)
  module Legion
    module Extensions
      module Helpers
        module Task
          def task_update(*); end
          def generate_task_log(**); end
        end
      end
    end
  end
end

# Stub Legion::Cache for in-memory testing
module Legion
  module Cache
    @store = {} # rubocop:disable ThreadSafety/MutableClassInstanceVariable

    def self.get(key)
      @store[key]
    end

    def self.set(key, value, ttl: nil) # rubocop:disable Lint/UnusedMethodArgument
      @store[key] = value
    end

    def self.delete(key)
      @store.delete(key)
    end

    def self.clear
      @store.clear
    end
  end
end

# Stub Legion::LLM for testing
module Legion
  module LLM
    # Default: return an approving review.
    # Specs override this for rejection scenarios.
    def self.chat(**kwargs) # rubocop:disable Lint/UnusedMethodArgument
      {
        content: <<~REVIEW
          ```json
          {
            "verdict": "approve",
            "confidence": 0.9,
            "issues": [],
            "summary": "Code looks good. Tests pass, no security concerns."
          }
          ```
        REVIEW
      }
    end

    def self.structured(**kwargs) # rubocop:disable Lint/UnusedMethodArgument
      { verdict: 'approve', confidence: 0.9, issues: [], summary: 'Looks good.' }
    end

    module Prompt
      def self.dispatch(*_args, **_kwargs)
        {
          content: <<~REVIEW
            ```json
            {
              "verdict": "approve",
              "confidence": 0.9,
              "issues": [],
              "summary": "Code looks good. Tests pass, no security concerns."
            }
            ```
          REVIEW
        }
      end
    end
  end
end

# Stub Legion::JSON for testing
module Legion
  module JSON
    def self.dump(obj)
      ::JSON.generate(obj)
    end

    def self.load(str)
      ::JSON.parse(str, symbolize_names: true)
    end
  end
end

# Stub Legion::Settings for testing
module Legion
  module Settings
    def self.dig(*_keys)
      nil
    end

    def self.[](_key)
      {}
    end
  end
end

require 'json'
require 'legion/extensions/validator'

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }

  config.before { Legion::Cache.clear }
end
