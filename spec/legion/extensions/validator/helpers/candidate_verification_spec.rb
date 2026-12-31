# frozen_string_literal: true

require 'support/native_candidate_project'

RSpec.describe Legion::Extensions::Validator::Helpers::CandidateVerification do
  include_context 'a native candidate project'

  def verify
    described_class.new(repo: work_item[:repo], binding: work_item[:verification_binding], base_ref: work_item[:base_ref]).call
  end

  it 'uses actual native source verification or reports the released component absence explicitly' do
    report = verify
    if native_contract
      expect(report).to include(success: true, schema_version: 2, status: :observed)
      expect(report[:implementation_ref]).to eq(work_item[:verification_binding][:implementation_ref])
      expect(report[:executions].map { |row| row[:check] }).to eq(%w[rspec rubocop])
      expect(native_launches).to eq(%w[rspec rubocop])
    else
      expect(report).to include(success: false, status: :unassessed, error: :candidate_verification_unsupported)
      expect(native_launches).to be_empty
    end
  end

  it 'refuses missing, mutable and unrelated candidate identities before project execution' do
    bindings = [nil, work_item[:verification_binding].merge(implementation_ref: 'HEAD'),
                work_item[:verification_binding].merge(implementation_ref: 'a' * 40)]
    bindings.each do |binding|
      report = described_class.new(repo: work_item[:repo], binding: binding, base_ref: work_item[:base_ref]).call
      expect(report).to include(success: false, status: :unassessed)
    end
    other = described_class.new(repo: { owner: 'other', name: 'ruby' }, binding: work_item[:verification_binding], base_ref: work_item[:base_ref])
    expect(other.call).to include(success: false, status: :unassessed)
    expect(native_launches).to be_empty
  end

  it 'rejects changed declared bytes and staged additions without accepting parsed clean metadata' do
    File.binwrite(File.join(project, 'lib/sandbox.rb'), "module Other; end\n")
    expect(verify).to include(success: false, status: :unassessed)
    declared = work_item[:verification_binding][:manifest][:entries].find { |entry| entry[:path] == 'lib/sandbox.rb' }
    File.binwrite(File.join(project, 'lib/sandbox.rb'), declared[:bytes])
    File.binwrite(File.join(project, 'added.rb'), '# uncommitted')
    Legion::Extensions::Exec::Runners::Git.add(path: project, files: ['added.rb'])
    expect(verify).to include(success: false, status: :unassessed)
    expect(native_launches).to be_empty
  end

  context 'with an observed failing suite' do
    let(:native_failed) { true }

    it 'retains a real complete failure rather than turning it into missing evidence' do
      report = verify
      if native_contract
        expect(report).to include(success: false, schema_version: 2, status: :observed)
        expect(report.dig(:rspec, :parsed, :failures)).to eq(1)
        expect(native_launches).to eq(%w[rspec rubocop])
      else
        expect(report).to include(status: :unassessed, error: :candidate_verification_unsupported)
      end
    end
  end

  context 'when material changes during verification' do
    let(:native_mutation) { -> { File.binwrite(File.join(project, 'lib/sandbox.rb'), '# changed during verification') } }

    it 'withholds the candidate despite successful child summaries' do
      expect(verify).to include(success: false, status: :unassessed)
      expect(native_launches).to eq(native_contract ? %w[rspec rubocop] : [])
    end
  end

  it 'rejects mismatched or corrupted native receipts after the genuine owner returns' do
    if native_contract
      allow(Legion::Extensions::Exec::Runners::Bundler).to receive(:verify_project).and_wrap_original do |original, **keywords|
        original.call(**keywords).merge(project_ref: 'another-project')
      end
    end
    expect(verify).to include(success: false, status: :unassessed)
    expect(native_launches).to eq(native_contract ? %w[rspec rubocop] : [])
  end
end
