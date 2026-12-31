# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'tmpdir'

# The source declaration is owned fixture data, not a snapshot of the receiver.
# Git commits are real; examples substitute only verification child processes.
class NativeCandidateProject
  BASE_FILES = {
    'Gemfile'              => "source 'https://rubygems.org'\n",
    'Gemfile.lock'         => '',
    '.gitignore'           => "tmp/\n.rspec_status\n",
    'lib/sandbox.rb'       => "module Sandbox\n  TIMEOUT = 30\nend\n",
    'spec/sandbox_spec.rb' => "RSpec.describe('timeout') { it('is bounded') { expect(Sandbox::TIMEOUT).to eq(60) } }\n"
  }.freeze

  attr_reader :path, :base_ref, :binding

  def initialize(path:, **)
    @path = path
    write_files(files: BASE_FILES)
    git('init', '--quiet')
    git('remote', 'add', 'origin', 'https://github.com/example/ruby.git')
    git('config', 'user.name', 'Fixture User')
    git('config', 'user.email', 'user@example.com')
    git('add', '.')
    git('commit', '--quiet', '-m', 'baseline')
    @base_ref = git('rev-parse', 'HEAD').strip
    @candidate_files = BASE_FILES.merge('lib/sandbox.rb' => BASE_FILES.fetch('lib/sandbox.rb').sub('30', '60'))
    write_files(files: @candidate_files)
    git('add', '.')
    git('commit', '--quiet', '-m', 'candidate')
    manifest = source_manifest(files: @candidate_files)
    contract = Legion::JSON.dump({ schema_version: 1, checks: %w[rspec rubocop], rspec_example_ids: ['./spec/sandbox_spec.rb[1:1]'],
                                   rubocop_paths: %w[Gemfile lib/sandbox.rb spec/sandbox_spec.rb] })
    @binding = {
      project_ref: 'example/ruby', scope_ref: 'scope-1', operation_id: 'verification-1', implementation_ref: git('rev-parse', 'HEAD').strip,
      manifest: manifest, source_set_digest: manifest[:source_set_digest], check_contract_ref: 'checks-1',
      check_contract_digest: Digest::SHA256.hexdigest(contract), check_contract: contract
    }
  end

  def work_item
    {
      repo_url: 'https://github.com/example/ruby.git',
      work_item_id: 'candidate-1', title: 'Bound the timeout', repo: { owner: 'example', name: 'ruby', language: 'ruby' },
      base_ref: base_ref, verification_binding: binding,
      config: { validation: { enabled: true, run_tests: true, run_lint: true } },
      pipeline: { stage: 'implemented', changes: ['lib/sandbox.rb'], trace: [], feedback_history: [], attempt: 0 }
    }
  end

  def source_manifest(files:, **)
    entries = files.map do |relative, bytes|
      { path: relative, role: 'source', mode: 0o644, byte_length: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes }
    end
    document = { schema_version: 1, entries: entries, dependencies: [], source_set_digest: nil }
    document[:source_set_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: document).source_set_digest
    document
  end

  def write_files(files:, **)
    files.each do |relative, bytes|
      target = File.join(path, relative)
      FileUtils.mkdir_p(File.dirname(target))
      File.binwrite(target, bytes)
      File.chmod(0o644, target)
    end
  end

  def git(*)
    output, error, status = Open3.capture3('git', '-C', path, *)
    raise "fixture Git operation failed: #{error}" unless status.success?

    output
  end
end

RSpec.shared_context 'a native candidate project' do
  let(:native_contract) { Gem.loaded_specs.fetch('lex-exec').version >= Gem::Version.new('0.1.26') }
  let(:project) { @native_project.path }
  let(:work_item) { @native_project.work_item }
  let(:native_launches) { [] }
  let(:native_failed) { false }
  let(:native_mutation) { nil }

  around do |example|
    previous_git = ENV.to_h.slice('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM')
    ENV['GIT_CONFIG_GLOBAL'] = File::NULL
    ENV['GIT_CONFIG_NOSYSTEM'] = '1'
    Dir.mktmpdir('validator-native-') do |directory|
      @native_project = NativeCandidateProject.new(path: File.realpath(directory))
      Legion::Settings.with_overlay(extensions: { validator: { projects: { 'example/ruby': @native_project.path } } }) { example.run }
    end
  ensure
    %w[GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM].each do |key|
      previous_git.key?(key) ? ENV[key] = previous_git[key] : ENV.delete(key)
    end
  end

  before do
    pending = {}
    bundle = Gem.bin_path('bundler', 'bundle')
    allow(Process).to receive(:spawn).and_wrap_original do |original, *arguments, **options|
      unless arguments[2] == bundle && arguments[3] == 'exec' && %w[rspec rubocop].include?(arguments[4])
        raise 'unexpected fixture Ruby execution' if arguments.include?(RbConfig.ruby)

        next original.call(*arguments, **options)
      end
      check = arguments[4]
      native_launches << check
      data = if check == 'rspec'
               {
                 summary:  { example_count: 1, failure_count: native_failed ? 1 : 0, pending_count: 0, errors_outside_of_examples_count: 0 },
                 examples: [{ id: './spec/sandbox_spec.rb[1:1]', status: native_failed ? 'failed' : 'passed' }]
               }
             else
               { summary: { inspected_file_count: 3, target_file_count: 3, offense_count: 0 },
                 files:   %w[Gemfile lib/sandbox.rb spec/sandbox_spec.rb].map { |file| { path: file, offenses: [] } } }
             end
      File.binwrite(arguments[arguments.index('--out') + 1], Legion::JSON.dump(data))
      exit_code = native_failed && check == 'rspec' ? 1 : 0
      status = instance_double(Process::Status, success?: exit_code.zero?, exited?: true, exitstatus: exit_code, termsig: nil)
      pid = 1_000_000 + native_launches.size
      waiter = double('verification child', join: true, value: status)
      pending[pid] = waiter
      native_mutation&.call if check == 'rubocop'
      pid
    end
    allow(Process).to receive(:detach).and_wrap_original do |original, pid|
      pending.fetch(pid) { original.call(pid) }
    end
  end
end
