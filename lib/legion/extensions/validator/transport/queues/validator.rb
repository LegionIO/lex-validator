# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Transport
        module Queues
          class Validator < Legion::Transport::Queue
            def queue_name
              'lex.validator.runners.validator'
            end

            def queue_options
              { durable: true }
            end

            def routing_key
              'lex.validator.runners.validator.#'
            end

            def exchange
              Legion::Extensions::Validator::Transport::Exchanges::Validator
            end
          end
        end
      end
    end
  end
end
