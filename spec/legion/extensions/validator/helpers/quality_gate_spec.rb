# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::QualityGate do
  describe '.score' do
    it 'returns a score hash with aggregate' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  1.0,
        quality:      1.0,
        security:     1.0
      )
      expect(result[:aggregate]).to be_a(Float)
    end

    it 'returns 1.0 aggregate for all perfect scores' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  1.0,
        quality:      1.0,
        security:     1.0
      )
      expect(result[:aggregate]).to eq(1.0)
    end

    it 'returns 0.0 aggregate for all zero scores' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to eq(0.0)
    end

    it 'weights completeness at 35%' do
      result = described_class.score(
        completeness: 1.0,
        correctness:  0.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.35)
    end

    it 'weights correctness at 35%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  1.0,
        quality:      0.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.35)
    end

    it 'weights quality at 20%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      1.0,
        security:     0.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.20)
    end

    it 'weights security at 10%' do
      result = described_class.score(
        completeness: 0.0,
        correctness:  0.0,
        quality:      0.0,
        security:     1.0
      )
      expect(result[:aggregate]).to be_within(0.01).of(0.10)
    end

    it 'includes individual scores in the result' do
      result = described_class.score(
        completeness: 0.8,
        correctness:  0.9,
        quality:      0.7,
        security:     1.0
      )
      expect(result[:completeness]).to eq(0.8)
      expect(result[:correctness]).to eq(0.9)
      expect(result[:quality]).to eq(0.7)
      expect(result[:security]).to eq(1.0)
    end
  end

  describe '.passing?' do
    it 'returns true when aggregate >= threshold' do
      score = described_class.score(completeness: 1.0, correctness: 1.0, quality: 1.0, security: 1.0)
      expect(described_class.passing?(score: score)).to be true
    end

    it 'returns false when aggregate < threshold' do
      score = described_class.score(completeness: 0.5, correctness: 0.5, quality: 0.5, security: 0.5)
      expect(described_class.passing?(score: score)).to be false
    end

    it 'keeps the precision needed for a custom cutoff without changing ordinary display precision' do
      values = { completeness: 2.fdiv(3), correctness: 1.0, quality: nil, security: nil }
      expect(described_class.score(**values)[:aggregate]).to eq(0.833)
      score = described_class.score(**values, threshold: 0.8332)
      expect(score[:aggregate]).to be > 0.8332
      expect(described_class.passing?(score: score, threshold: 0.8332)).to be(true)
      expect(described_class.passing?(score: score, threshold: 0.8334)).to be(false)
      expect(described_class.passing?(score: { aggregate: 0.833 }, threshold: 0.8332)).to be(false)
    end

    it 'keeps a saved tie after changing the weights' do
      score = described_class.score(completeness: 0.6, correctness: 1.0, quality: nil, security: nil)
      stored = Legion::JSON.load(Legion::JSON.dump(score))
      expect(stored[:aggregate]).to eq(0.8)
      [0.3504, 0.3496].each do |weight|
        weights = { completeness: weight, correctness: 0.7 - weight }
        Legion::Settings.with_overlay(extensions: { validator: { quality_weights: weights } }) do
          expect(described_class.passing?(score: stored)).to be(true)
          expect(described_class.passing?(score: stored, threshold: 0.8)).to be(true)
          expect(described_class.passing?(score: stored, threshold: 0.8001)).to be(false)
        end
      end
    end

    it 'keeps the configured decision when a custom comparison is less demanding' do
      score = described_class.score(completeness: 121.fdiv(202), correctness: 1.0, quality: nil, security: nil, threshold: 0.7)
      expect(described_class.passing?(score: score)).to be(false)
      expect(described_class.passing?(score: score, threshold: 0.7)).to be(true)
    end

    it 'only compares the supplied aggregate when the threshold is explicit' do
      score = { completeness: 1.0, correctness: 1.0, quality: nil, security: nil, aggregate: 0.7 }
      expect(described_class).not_to receive(:settings)
      expect(described_class.passing?(score: score, threshold: 0.8)).to be(false)
      expect(described_class.passing?(score: score, threshold: 0.7)).to be(true)
    end

    it 'uses custom threshold when provided' do
      score = described_class.score(completeness: 0.6, correctness: 0.6, quality: 0.6, security: 0.6)
      expect(described_class.passing?(score: score, threshold: 0.5)).to be true
    end

    it 'uses default threshold of 0.8' do
      score = { aggregate: 0.79 }
      expect(described_class.passing?(score: score)).to be false

      score = { aggregate: 0.80 }
      expect(described_class.passing?(score: score)).to be true
    end
  end

  describe '.measure' do
    include_context 'a verified Ruby project'

    subject(:measured) { described_class.measure(verification: verification) }

    it 'uses only measured dimensions and does not award points for a missing review or scan' do
      suite[:pending] = 2
      expect(measured).to include(success: true, status: :passed, verdict: 'approved', measured_dimensions: %i[completeness correctness])
      expect(measured[:score]).to eq(completeness: 0.75, correctness: 1.0, quality: nil, security: nil, aggregate: 0.875)
      expect(measured.dig(:checks, :rspec, :parsed)).to eq(suite)
      expect(measured.dig(:checks, :rubocop, :parsed)).to eq(lint)
    end

    it 'preserves the true side of the cutoff, including exact ties, when reporting the score' do
      [[202, 81, 0.8, false], [5, 2, 0.8, true], [9, 3, 0.8332, true], [2001, 1, 1.0, false]].each do |count, pending, cutoff, expected|
        suite.merge!(examples: count, pending: pending)
        Legion::Settings.with_overlay(extensions: { validator: { quality_gate_threshold: cutoff } }) do
          result = described_class.measure(verification: verification)
          expect(result[:success]).to be(expected)
          expect(result[:status]).to eq(expected ? :passed : :failed)
          expect(result.dig(:score, :aggregate) >= cutoff).to be(expected)
          expect(described_class.passing?(score: result[:score])).to be(expected)
        end
      end
    end

    it 'withholds a cancelled run and a clean exit with incompatible completion metadata' do
      missing = [{ skip_reason: 'waiting' }, { success: false }, { error: :unverified_checks }]
      missing.each do |fields|
        report = verification.merge(rspec: verification[:rspec].merge(fields))
        expect(described_class.measure(verification: report)).to include(status: :unassessed, success: false)
      end
      expect(described_class.measure(verification: verification.merge(skip_reason: 'waiting'))).to include(status: :unassessed)
    end

    it 'requires complete scan results even with an explicit approval' do
      clean = { status: :passed, success: true, files_scanned: 2, findings: [], clean: true }
      expect(described_class.measure(verification: verification, security: clean)).to include(status: :passed)
      [{ timeout: true }, { truncated: true }, { skipped: true }, { error: :unavailable }].each do |interruption|
        result = described_class.measure(verification: verification, security: clean.merge(interruption))
        expect(result).to include(status: :unassessed, success: false)
        expect(result.dig(:score, :aggregate)).to be_nil
      end
    end

    it 'requires the complete panel and its verdict to agree with every reviewer' do
      decision = { verdict: 'approve', confidence: 0.9, issues: [], summary: 'Clear.' }
      panel = { status: :passed, success: true, verdict: 'approved', reviews: [decision] }
      expect(described_class.measure(verification: verification, review: panel)).to include(status: :passed)
      [{ verdict: 'rejected' }, { issues: ['Unsettled'] }, { merged_feedback: ['Missing evidence'] }, { timeout: true }, { error: :timeout },
       { reviews: [decision.merge(issues: ['Missing evidence'])] }, { reviews: [decision.except(:summary)] }].each do |fields|
        result = described_class.measure(verification: verification, review: panel.merge(fields))
        expect(result).to include(status: :unassessed, verdict: 'rejected')
        expect(result.dig(:score, :quality)).to be_nil
      end
    end

    it 'honors the configured threshold' do
      suite[:pending] = 2
      Legion::Settings.with_overlay(extensions: { validator: { quality_gate_threshold: 0.9 } }) do
        expect(measured).to include(success: false, verdict: 'rejected', status: :failed)
      end
    end

    it 'uses operator weights when measuring a partial score' do
      suite[:pending] = 2
      Legion::Settings.with_overlay(extensions: { validator: { quality_weights: { completeness: 0.75, correctness: 0.25 } } }) do
        expect(measured.dig(:score, :aggregate)).to eq(0.813)
      end
    end

    it 'does not let a high aggregate override a single failing example' do
      suite.merge!(failures: 1, passed: false)
      verification[:rspec].merge!(success: false, exit_code: 1)
      verification[:success] = false
      verification.delete(:rubocop)
      expect(measured.dig(:score, :completeness)).to eq(0.875)
      expect(measured.dig(:score, :correctness)).to be_nil
      expect(measured).to include(success: false, status: :failed, verdict: 'rejected')
    end

    it 'rejects errors outside examples even when all examples passed' do
      suite[:errors_outside_of_examples] = 1
      expect(measured).to include(status: :failed, success: false)
      expect(measured.dig(:score, :completeness)).to eq(0.0)
    end

    it 'rejects a clean-looking report with a nonzero exit' do
      verification[:rubocop][:exit_code] = 2
      expect(measured).to include(status: :failed, success: false)
      expect(measured.dig(:score, :correctness)).to eq(0.0)
    end

    it 'requires a positive lint file count' do
      lint[:files] = 0
      expect(measured).to include(status: :unassessed, success: false)
      expect(measured.dig(:score, :correctness)).to be_nil
    end

    it 'handles empty and all-pending suites without an invented pass rate' do
      [0, 7].each do |total|
        suite.merge!(examples: total, pending: total)
        result = described_class.measure(verification: verification)
        expect(result).to include(status: :unassessed, verdict: 'rejected')
        expect(result.dig(:score, :completeness)).to be_nil
      end
    end

    it 'rejects inconsistent counts, missing exit codes and malformed success values' do
      [{ parsed: suite.merge(pending: -1) }, { parsed: suite.merge(failures: 9) }, { parsed: suite.merge(examples: '8') },
       { parsed: suite.except(:errors_outside_of_examples) }, { success: 'true' }, { exit_code: nil }].each do |field|
        result = described_class.measure(verification: verification.merge(rspec: verification[:rspec].merge(field)))
        expect(result).to include(status: :unassessed, verdict: 'rejected')
      end
    end

    it 'distinguishes unavailable reports from measured failures' do
      [nil, [], { success: true }, { success: false, error: :timeout }, { rspec: { error: :invalid_report } }].each do |report|
        result = described_class.measure(verification: report)
        expect(result).to include(success: false, verdict: 'rejected', status: :unassessed, measured_dimensions: [])
        expect(result.dig(:score, :aggregate)).to be_nil
        expect(result[:issues]).not_to be_empty
      end
    end

    it 'requires the overall project check to succeed' do
      verification.merge!(success: false, error: :timeout)
      expect(measured).to include(status: :unassessed, success: false)
      expect(measured.dig(:score, :aggregate)).to be_nil
    end

    it 'requires complete reports even when they contain passing counts' do
      %i[timeout truncated skipped].each do |flag|
        report = verification.merge(rspec: verification[:rspec].merge(flag => true))
        result = described_class.measure(verification: report)
        expect(result).to include(status: :unassessed, success: false)
        expect(result.dig(:score, :aggregate)).to be_nil
        expect(result[:measured_dimensions]).to eq([:correctness])
      end
    end

    it 'refuses to score optional passes with no files or reviewers' do
      empty_scan = { success: true, status: :passed, clean: true, files_scanned: 0, findings: [] }
      empty_review = { success: true, status: :passed, reviews: [] }
      result = described_class.measure(verification: verification, review: empty_review, security: empty_scan)
      expect(result).to include(success: false, status: :unassessed, measured_dimensions: %i[completeness correctness])
      expect(result[:score]).to include(security: nil, quality: nil, aggregate: nil)
    end

    it 'retains valid partial evidence when another mandatory check is absent' do
      verification.delete(:rubocop)
      expect(measured).to include(status: :unassessed, measured_dimensions: [:completeness])
      expect(measured[:score]).to include(completeness: 1.0, aggregate: nil)
    end

    it 'does not leak process output or unrelated fields' do
      verification[:rspec][:stdout] = 'irrelevant output'
      suite[:debug] = 'irrelevant output'
      expect(measured.inspect).not_to include('irrelevant output')
    end
  end
end
