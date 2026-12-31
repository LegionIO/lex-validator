# frozen_string_literal: true

require 'legion/json/helper'
require 'legion/extensions/validator/helpers/validation'

module Legion
  module Extensions
    module Validator
      module Runners
        module Validator
          include Legion::JSON::Helper
          include Legion::Logging::Helper
          extend self

          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

            definition :validate,
                       desc:    'Measure validation checks for a configured local Ruby project',
                       inputs:  { work_item: { type: :hash }, results: { type: %i[hash string] }, args: { type: :hash } },
                       outputs: { success: { type: :boolean }, work_item: { type: :hash }, status: { type: :string } }
          end

          def validate(results: nil, work_item: nil, args: nil, **)
            Legion::Extensions::Validator::Helpers::Validation.validate(results: results, work_item: work_item, args: args)
          end
        end
      end
    end
  end
end
