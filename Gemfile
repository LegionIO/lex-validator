# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

group :test do
  exec_path = File.expand_path('.ci-dependencies/lex-exec', __dir__)
  if File.file?(File.join(exec_path, 'lex-exec.gemspec'))
    gem 'lex-exec', path: exec_path
  else
    gem 'lex-exec', '= 0.1.25'
  end
  github_path = File.expand_path('.ci-dependencies/lex-github', __dir__)
  if File.file?(File.join(github_path, 'lex-github.gemspec'))
    gem 'lex-github', path: github_path
  else
    gem 'lex-github', '= 0.3.8'
  end
  gem 'rake'
  gem 'rspec', '~> 3.13'
  gem 'rspec_junit_formatter'
  gem 'rubocop', '~> 1.75'
  gem 'rubocop-legion', '~> 0.1', require: false
  gem 'rubocop-rspec'
  gem 'simplecov'
end
