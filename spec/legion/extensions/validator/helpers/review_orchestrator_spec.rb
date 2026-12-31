# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::ReviewOrchestrator do
  include_context 'a reviewer'

  let(:work_item) do
    {
      work_item_id: 'example-001',
      title:        'Update tests',
      repo:         { owner: 'example', name: 'ruby', language: 'ruby' },
      config:       { estimated_difficulty: 0.5 },
      pipeline:     { changes: ['lib/example.rb'] }
    }
  end

  describe '.review' do
    it 'requires every reviewer to approve' do
      result = described_class.review(work_item: work_item, diff: '+ new code', k: 3)
      expect(result).to include(success: true, status: :passed, verdict: 'approved', merged_feedback: [])
      expect(result[:reviews].size).to eq(3)
    end

    it 'uses the native structured operation with the review schema and routing constraints' do
      described_class.review(work_item: work_item, diff: '+ new code', k: 1)
      expect(prompt).to have_received(:structured).with(
        hash_including(messages: [hash_including(role: 'user', content: include('+ new code'))],
                       schema: described_class::REVIEW_SCHEMA, intent: { capability: :moderate }, exclude: {})
      )
    end

    it 'withholds approval for invalid or interrupted structured results' do
      [{ valid: false, data: approval }, { valid: true, data: approval, truncated: true },
       { valid: true, data: approval.merge(issues: ['Known issue']) }].each do |response|
        allow(prompt).to receive(:structured).and_return(response)
        expect(described_class.review(work_item: work_item, diff: '+ code', k: 1)).to include(success: false, status: :unassessed)
      end
    end

    it 'propagates programming faults from a reviewer' do
      [NoMethodError, TypeError, ArgumentError, FrozenError, NotImplementedError].each do |error|
        allow(prompt).to receive(:structured).and_raise(error, 'invalid reviewer implementation')
        expect { described_class.review(work_item: work_item, diff: '+ code', k: 1) }.to raise_error(error)
      end
    end

    it 'preserves dissent and deduplicates feedback' do
      rejection = response_for(approval.merge(verdict: 'reject', issues: ['Needs coverage']))
      allow(prompt).to receive(:structured).and_return(response_for(approval), rejection, rejection)
      result = described_class.review(work_item: work_item, diff: '+ code', k: 3)
      expect(result).to include(success: false, status: :failed, verdict: 'rejected', merged_feedback: ['Needs coverage'])
    end

    it 'does not count missing or excessive reviewers as approval' do
      [0, -1, 100, '2'].each do |count|
        result = described_class.review(work_item: work_item, diff: '+ code', k: count)
        expect(result).to include(success: false, status: :unassessed, verdict: 'rejected', reviews: [])
      end
      expect(prompt).not_to have_received(:structured)
    end

    it 'requires a nonempty diff' do
      result = described_class.review(work_item: work_item, diff: '  ', k: 3)
      expect(result).to include(status: :unassessed, verdict: 'rejected', error: :missing_diff)
      expect(prompt).not_to have_received(:structured)
    end

    it 'fails closed on a reviewer error without exposing exception text' do
      allow(prompt).to receive(:structured).and_raise(RuntimeError, 'private details')
      allow(described_class).to receive(:handle_exception)
      result = described_class.review(work_item: work_item, diff: '+ code', k: 1)
      expect(result).to include(success: false, status: :unassessed, verdict: 'rejected')
      expect(result[:merged_feedback]).to eq(['Reviewer 0 unavailable'])
      expect(described_class).to have_received(:handle_exception)
    end

    it 'distinguishes a timeout from an observed rejection' do
      future = instance_double(Concurrent::Future, value: nil, rejected?: false)
      allow(Concurrent::Future).to receive(:execute).and_return(future)
      result = described_class.review(work_item: work_item, diff: '+ code', k: 1)
      expect(result).to include(status: :unassessed, verdict: 'rejected')
      expect(result[:merged_feedback]).to include(match(/timed out/))
    end
  end

  describe '.parse_review_response' do
    it 'extracts JSON from a fenced code block' do
      content = "review\n\x60\x60\x60json\n#{Legion::JSON.dump(approval)}\n\x60\x60\x60"
      expect(described_class.parse_review_response(content: content)).to eq(approval)
    end

    it 'does not strip interruption flags from an otherwise valid approval' do
      [{ error: 'stopped' }, { timeout: true }, { skipped: true }, { truncated: true }].each do |flags|
        result = described_class.parse_review_response(content: Legion::JSON.dump(approval.merge(flags)))
        expect(result).to include(verdict: 'reject', error: :invalid_review)
      end
    end

    it 'handles a raw rejection' do
      content = '{"verdict":"reject","confidence":0.5,"issues":["Bad code"],"summary":"Needs work"}'
      expect(described_class.parse_review_response(content: content)).to include(verdict: 'reject', issues: ['Bad code'])
    end

    it 'cannot certify a malformed or contradictory review' do
      allow(described_class).to receive(:handle_exception)
      [nil, 'not JSON', '[]', '{"verdict":"approve"}', Legion::JSON.dump(approval.merge(issues: ['Known issue']))].each do |content|
        expect(described_class.parse_review_response(content: content)).to include(verdict: 'reject', error: :invalid_review)
      end
      expect(described_class).to have_received(:handle_exception).once
    end
  end

  describe '.intent_for_reviewer' do
    it 'varies capability across reviewers' do
      intents = (0..2).map { |i| described_class.intent_for_reviewer(index: i, base_difficulty: 0.5) }
      expect(intents.map { |intent| intent[:capability] }).to contain_exactly(:basic, :moderate, :reasoning)
    end
  end
end
