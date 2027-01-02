# frozen_string_literal: true

require 'support/native_host'
require 'support/native_candidate_project'
require 'legion/extensions/validator/runners/project'

RSpec.describe Legion::Extensions::Validator::Runners::Project, 'native material custody' do
  include_context 'a native candidate project'

  let(:custody_available) { Gem.loaded_specs['lex-developer'] && Gem.loaded_specs['lex-developer'].version >= Gem::Version.new('0.1.8') }
  let(:producer_report) { Legion::Extensions::Validator::Helpers::TestRunner.verify_project(worktree_path: project, binding: work_item[:verification_binding]) }

  before { allow(SecureRandom).to receive(:uuid).and_return('native-rspec', 'native-rubocop') }

  it 'uses genuine selected material custody for replay and both interruption boundaries, or explicitly reports its absence' do
    if File.directory?('.ci-dependencies')
      expected_versions = { 'lex-developer' => '0.1.15', 'lex-tasker' => '0.4.17', 'lex-exec' => '0.1.27', 'lex-github' => '0.3.19' }
      expected_versions.each do |name, version|
        expect(Gem.loaded_specs[name]&.version&.to_s).to eq(version), "native companion #{name} must be actually activated"
      end
    end
    unless custody_available
      result = described_class.measure(scope_ref: 'scope-1', operation_id: 'measure-1', input_ref: 'measure-input', input_digest: 'a' * 64)
      expect(result).to include(success: false, reason: :custody_unavailable)
      next
    end

    bytes = Legion::JSON.dump(producer_report)
    expected = work_item[:verification_binding].slice(*Legion::Extensions::Validator::Helpers::CandidateVerification::IDENTITY_KEYS).merge(
      checks: %w[rspec rubocop], execution_refs: %w[native-rspec native-rubocop], report_digest: producer_report[:report_digest]
    )
    fixture = File.expand_path('../../../../fixtures/native_project_measurement.rb', __dir__)
    Dir.mktmpdir('validator-material-') do |directory|
      input = File.join(directory, 'report.json')
      File.binwrite(input, Legion::JSON.dump({ bytes: bytes, digest: Digest::SHA256.hexdigest(bytes), expected: expected }))
      scenarios = %w[clean lost_ack lost_completion held_next]
      if Gem.loaded_specs['lex-developer'].version >= Gem::Version.new('0.1.15')
        scenarios += %w[local_clean local_lost_ack local_lost_completion local_held_next]
      end
      tasker = Gem.loaded_specs['lex-tasker']
      scenarios += %w[next_success next_graph_changed] if tasker && tasker.version >= Gem::Version.new('0.4.17')
      scenarios.each do |scenario|
        database = File.join(directory, "#{scenario}.db")
        environment = { 'LEGION_MODE' => 'infra', 'LEGION_DNS_BOOTSTRAP' => 'false' }
        allow(Process).to receive(:spawn).with(hash_including(environment), RbConfig.ruby, fixture, input, database, scenario, any_args).and_call_original
        stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, fixture, input, database, scenario)
        expect(status.success?).to be(true), stderr
        expect(stdout).to include("native-project-material-replay-passed:#{scenario}")
      end
    end
    expect(native_launches).to eq(%w[rspec rubocop])
  end
end
