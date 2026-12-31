# frozen_string_literal: true

require File.expand_path('lib/legion/extensions/validator/version', __dir__)

Gem::Specification.new do |spec|
  spec.name          = 'lex-validator'
  spec.version       = Legion::Extensions::Validator::VERSION
  spec.authors       = ['Esity']
  spec.email         = ['matthewdiverson@gmail.com']

  spec.summary       = 'Legion::Extensions::Validator'
  spec.description   = 'Fleet pipeline validation: tests, lint, security scan, adversarial LLM review'
  spec.homepage      = 'https://github.com/LegionIO/lex-validator'
  spec.license       = 'MIT'
  spec.required_ruby_version = '>= 3.4'

  spec.metadata['homepage_uri']          = spec.homepage
  spec.metadata['source_code_uri']       = 'https://github.com/LegionIO/lex-validator'
  spec.metadata['changelog_uri']         = 'https://github.com/LegionIO/lex-validator'
  spec.metadata['documentation_uri']     = 'https://github.com/LegionIO/lex-validator'
  spec.metadata['bug_tracker_uri']       = 'https://github.com/LegionIO/lex-validator/issues'
  spec.metadata['rubygems_mfa_required'] = 'true'

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    `git ls-files -z`.split("\x0").reject { |file| file == '.rspec_status' || file.start_with?('test/', 'spec/', 'features/', 'tmp/') }
  end
  spec.require_paths = ['lib']

  spec.add_dependency 'concurrent-ruby', '>= 1.1'
  spec.add_dependency 'legion-cache', '>= 1.3.11'
  spec.add_dependency 'legion-crypt', '>= 1.4.9'
  spec.add_dependency 'legion-data', '>= 1.4.17'
  spec.add_dependency 'legion-json', '>= 1.2.1'
  spec.add_dependency 'legion-llm', '>= 0.16.9'
  spec.add_dependency 'legion-logging', '>= 1.3.2'
  spec.add_dependency 'legion-settings', '>= 1.4.2'
  spec.add_dependency 'legion-transport', '>= 1.3.9'

  spec.add_development_dependency 'rspec', '~> 3.13'
  spec.add_development_dependency 'rspec_junit_formatter'
  spec.add_development_dependency 'rubocop', '~> 1.75'
  spec.add_development_dependency 'rubocop-rspec'
  spec.add_development_dependency 'simplecov'
end
