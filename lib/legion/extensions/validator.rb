# frozen_string_literal: true

require_relative 'validator/version'

module Legion
  module Extensions
    module Validator
      extend Legion::Extensions::Core if defined?(Legion::Extensions::Core)
    end
  end
end
