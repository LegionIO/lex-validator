# frozen_string_literal: true

require 'support/native_candidate_project'

RSpec.describe Legion::Extensions::Validator::Helpers::TestRunner, '.verify_report' do
  include_context 'a native candidate project'

  let(:producer_report) { described_class.verify_project(worktree_path: project, binding: work_item[:verification_binding]) }
  let(:material_bytes) { Legion::JSON.dump(producer_report) }
  let(:verification) { Legion::JSON.load(material_bytes) }
  let(:expected) do
    work_item[:verification_binding].slice(*Legion::Extensions::Validator::Helpers::CandidateVerification::IDENTITY_KEYS).merge(
      checks: %w[rspec rubocop], execution_refs: %w[verification-rspec verification-rubocop],
      report_digest: producer_report[:report_digest], material_bytes: material_bytes,
      material_digest: Digest::SHA256.hexdigest(material_bytes)
    )
  end

  before { allow(SecureRandom).to receive(:uuid).and_return('verification-rspec', 'verification-rubocop') }

  it 'reads exact native bytes without a checkout lookup or another execution' do
    original = verification
    allow(described_class).to receive(:verify_project).and_call_original
    result = described_class.verify_report(verification: original, expected: expected)
    expect(result).to include(success: true, schema_version: 2, execution_refs: expected[:execution_refs])
    expect(result[:verified_binding]).to include(project_ref: 'example/ruby', report_digest: expected[:report_digest])
    expect(Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: result))
      .to include(success: true, status: :passed, claim: :project_verification)
    expect(described_class).not_to have_received(:verify_project)
    expect(native_launches).to eq(%w[rspec rubocop])
  end

  it 'requires independent binding, report and ordered execution commitments' do
    original = verification
    changes = [{ project_ref: 'other' }, { source_set_digest: 'a' * 64 }, { operation_id: 'other' },
               { check_contract_digest: 'b' * 64 }, { report_digest: 'c' * 64 },
               { execution_refs: expected[:execution_refs].reverse }, { execution_refs: %w[same same] }, { checks: ['rspec'] }]
    changes.each do |change|
      expect(described_class.verify_report(verification: original, expected: expected.merge(change)))
        .to include(success: false, status: :unassessed)
    end
    expect(native_launches).to eq(%w[rspec rubocop])
  end

  it 'keeps exact material bytes distinct from the native canonical report digest' do
    original = verification
    invalid = [expected.merge(material_digest: '0' * 64), expected.except(:material_bytes), expected.except(:material_digest)]
    invalid.each do |binding|
      expect(described_class.verify_report(verification: original, expected: binding)).to include(success: false, status: :unassessed)
    end
    expect(described_class.verify_report(verification: original.merge(project_ref: 'changed'), expected: expected))
      .to include(success: false, status: :unassessed)
  end

  it 'keeps unbound reports local and rejects an unsupported native suite adapter' do
    expect(described_class.verify_report(verification: { success: true }, expected: {})).to include(success: false, status: :unassessed)
    expect(described_class.verify_report(verification: verification, expected: expected.merge(adapter: 'python')))
      .to include(success: false, status: :unassessed, error: :unsupported_adapter)
  end

  context 'with a complete native failure serialized as project material' do
    let(:native_failed) { true }

    it 'preserves the measured failure across JSON symbol conversion' do
      result = described_class.verify_report(verification: verification, expected: expected)
      expect(result).to include(success: false, schema_version: 2)
      measured = Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: result)
      expect(measured).to include(success: false, status: :failed, verdict: 'rejected', claim: :project_verification)
      expect(measured.dig(:checks, :rspec, :status)).to eq(:failed)
      expect(native_launches).to eq(%w[rspec rubocop])
    end
  end
end
