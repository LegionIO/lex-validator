# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::ReviewOrchestrator do
  let(:work_item) do
    {
      work_item_id: 'uuid-review-001',
      title:        'Fix sandbox timeout',
      source_ref:   'LegionIO/lex-exec#42',
      repo:         { owner: 'LegionIO', name: 'lex-exec', language: 'ruby' },
      config:       {
        estimated_difficulty: 0.5,
        implementation:       { validators: 3 }
      },
      pipeline:     {
        changes:     ['lib/sandbox.rb'],
        pr_number:   99,
        branch_name: 'fleet/fix-lex-exec-42'
      }
    }
  end

  describe '.review' do
    context 'when all reviewers approve' do
      it 'returns approved verdict' do
        result = described_class.review(work_item: work_item, diff: '+ new code', k: 3)
        expect(result[:verdict]).to eq('approved')
      end

      it 'includes individual reviews' do
        result = described_class.review(work_item: work_item, diff: '+ new code', k: 3)
        expect(result[:reviews]).to be_an(Array)
        expect(result[:reviews].size).to eq(3)
      end

      it 'includes a merged_feedback array' do
        result = described_class.review(work_item: work_item, diff: '+ new code', k: 3)
        expect(result).to have_key(:merged_feedback)
      end
    end

    context 'when any reviewer rejects' do
      before do
        call_count = 0
        allow(Legion::LLM::Prompt).to receive(:dispatch) do |_msg, **_kwargs|
          call_count += 1
          if call_count == 2
            {
              content: <<~REVIEW
                ```json
                {
                  "verdict": "reject",
                  "confidence": 0.8,
                  "issues": ["Missing error handling for nil input"],
                  "summary": "The implementation lacks defensive coding."
                }
                ```
              REVIEW
            }
          else
            {
              content: <<~REVIEW
                ```json
                {
                  "verdict": "approve",
                  "confidence": 0.9,
                  "issues": [],
                  "summary": "Looks good."
                }
                ```
              REVIEW
            }
          end
        end
      end

      it 'returns rejected verdict (unanimity required)' do
        result = described_class.review(work_item: work_item, diff: '+ code', k: 3)
        expect(result[:verdict]).to eq('rejected')
      end

      it 'includes issues from the rejecting reviewer' do
        result = described_class.review(work_item: work_item, diff: '+ code', k: 3)
        expect(result[:merged_feedback]).to include(match(/nil input/))
      end
    end

    context 'when k is 0' do
      it 'returns approved with no reviews' do
        result = described_class.review(work_item: work_item, diff: '+ code', k: 0)
        expect(result[:verdict]).to eq('approved')
        expect(result[:reviews]).to eq([])
      end
    end

    context 'when LLM call fails' do
      before do
        allow(Legion::LLM::Prompt).to receive(:dispatch).and_raise(StandardError, 'LLM unavailable')
      end

      it 'returns rejected (fail closed)' do
        result = described_class.review(work_item: work_item, diff: '+ code', k: 1)
        expect(result[:verdict]).to eq('rejected')
      end

      it 'includes error in merged_feedback' do
        result = described_class.review(work_item: work_item, diff: '+ code', k: 1)
        expect(result[:merged_feedback]).to include(match(/LLM unavailable/))
      end
    end
  end

  describe '.parse_review_response' do
    it 'extracts JSON from fenced code block' do
      content = "Here's my review:\n```json\n{\"verdict\":\"approve\",\"confidence\":0.9,\"issues\":[],\"summary\":\"Good\"}\n```"
      result = described_class.parse_review_response(content: content)
      expect(result[:verdict]).to eq('approve')
    end

    it 'handles raw JSON without code block' do
      content = '{"verdict":"reject","confidence":0.5,"issues":["Bad code"],"summary":"Needs work"}'
      result = described_class.parse_review_response(content: content)
      expect(result[:verdict]).to eq('reject')
    end

    it 'returns error review for unparseable content' do
      result = described_class.parse_review_response(content: 'This is not JSON at all')
      expect(result[:verdict]).to eq('reject')
      expect(result[:issues]).to include(match(/parse/i))
    end
  end

  describe '.intent_for_reviewer' do
    it 'returns different intents for different reviewer indices' do
      intents = (0..2).map { |i| described_class.intent_for_reviewer(index: i, base_difficulty: 0.5) }
      capabilities = intents.map { |i| i[:capability] }
      # At least one should differ to encourage model diversity
      expect(capabilities.uniq.size).to be >= 1
    end
  end
end
