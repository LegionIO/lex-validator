# frozen_string_literal: true

source 'https://rubygems.org'
gemspec

group :test do
  gem 'legionio', '>= 1.9.52', require: false
  # Preview Ruby's ABI can differ from precompiled SQLite extension builds.
  gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?
  tasker_path = File.expand_path('.ci-dependencies/lex-tasker', __dir__)
  gem 'lex-tasker', path: tasker_path if File.file?(File.join(tasker_path, 'lex-tasker.gemspec'))
  developer_path = File.expand_path('.ci-dependencies/lex-developer', __dir__)
  gem 'lex-developer', path: developer_path if File.file?(File.join(developer_path, 'lex-developer.gemspec'))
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
