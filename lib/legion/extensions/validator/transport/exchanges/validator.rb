# frozen_string_literal: true

module Legion
  module Extensions
    module Validator
      module Transport
        module Exchanges
          class Validator < Legion::Transport::Exchange
            def exchange_name
              'lex.validator'
            end

            def exchange_options
              { type: 'topic', durable: true }
            end
          end
        end
      end
    end
  end
end
