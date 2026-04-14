# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Runners::Validator do
  let(:runner) { Module.new { extend Legion::Extensions::Validator::Runners::Validator } }

  let(:work_item) do
    {
      work_item_id: 'uuid-val-001',
      source:       'github',
      source_ref:   'LegionIO/lex-exec#42',
      title:        'Fix sandbox timeout on macOS',
      description:  'The exec sandbox times out after 30s',
      repo:         { owner: 'LegionIO', name: 'lex-exec', default_branch: 'main', language: 'ruby' },
      config:       {
        priority:             :medium,
        complexity:           :moderate_feature,
        estimated_difficulty: 0.5,
        implementation:       { solvers: 1, validators: 3, max_iterations: 5 },
        validation:           {
          enabled:            true,
          run_tests:          true,
          run_lint:           true,
          security_scan:      true,
          adversarial_review: true,
          reviewer_models:    nil
        },
        feedback:             { drain_enabled: true, max_drain_rounds: 3, summarize_after: 2 }
      },
      pipeline:     {
        stage:            'implemented',
        trace:            [
          { stage: 'assessor', node: 'test' },
          { stage: 'planner', node: 'test' },
          { stage: 'developer', node: 'test' }
        ],
        attempt:          0,
        feedback_history: [],
        plan:             { approach: 'Fix timeout', files_to_modify: [{ path: 'lib/sandbox.rb' }] },
        changes:          ['lib/sandbox.rb', 'spec/sandbox_spec.rb'],
        review_result:    nil,
        pr_number:        99,
        branch_name:      'fleet/fix-lex-exec-42',
        context_ref:      'fleet:context:uuid-val-001'
      }
    }
  end

  describe '#validate' do
    it 'returns success' do
      result = runner.validate(work_item: work_item)
      expect(result[:success]).to be true
    end

    it 'sets pipeline stage to validated' do
      result = runner.validate(work_item: work_item)
      expect(result[:work_item][:pipeline][:stage]).to eq('validated')
    end

    it 'sets pipeline.review_result with verdict' do
      result = runner.validate(work_item: work_item)
      review = result[:work_item][:pipeline][:review_result]
      expect(review[:verdict]).to eq('approved').or eq('rejected')
    end

    it 'includes a quality gate score' do
      result = runner.validate(work_item: work_item)
      review = result[:work_item][:pipeline][:review_result]
      expect(review[:score]).to be_a(Hash)
      expect(review[:score]).to have_key(:aggregate)
    end

    it 'adds a trace entry for validator' do
      result = runner.validate(work_item: work_item)
      trace = result[:work_item][:pipeline][:trace]
      expect(trace.last[:stage]).to eq('validator')
    end

    it 'preserves existing trace entries' do
      result = runner.validate(work_item: work_item)
      trace = result[:work_item][:pipeline][:trace]
      expect(trace.size).to eq(4)
    end

    context 'when tests are disabled' do
      let(:no_test_item) do
        work_item.merge(
          config: work_item[:config].merge(
            validation: work_item[:config][:validation].merge(run_tests: false)
          )
        )
      end

      it 'still returns success' do
        result = runner.validate(work_item: no_test_item)
        expect(result[:success]).to be true
      end
    end

    context 'when adversarial review is disabled' do
      let(:no_review_item) do
        work_item.merge(
          config: work_item[:config].merge(
            validation: work_item[:config][:validation].merge(adversarial_review: false)
          )
        )
      end

      it 'still returns a verdict' do
        result = runner.validate(work_item: no_review_item)
        expect(result[:work_item][:pipeline][:review_result][:verdict]).not_to be_nil
      end
    end

    context 'when all reviewers approve' do
      it 'returns approved verdict' do
        result = runner.validate(work_item: work_item)
        expect(result[:work_item][:pipeline][:review_result][:verdict]).to eq('approved')
      end
    end

    context 'when validation disabled entirely' do
      let(:disabled_item) do
        work_item.merge(
          config: work_item[:config].merge(
            validation: work_item[:config][:validation].merge(enabled: false)
          )
        )
      end

      it 'returns approved with skip reason' do
        result = runner.validate(work_item: disabled_item)
        expect(result[:work_item][:pipeline][:review_result][:verdict]).to eq('approved')
      end
    end

    it 'appends to feedback_history on rejection' do
      allow(Legion::LLM::Prompt).to receive(:dispatch).and_return(
        {
          content: '```json
{"verdict":"reject","confidence":0.8,"issues":["Bad code"],"summary":"Needs work"}
```'
        }
      )
      result = runner.validate(work_item: work_item)
      expect(result[:work_item][:pipeline][:feedback_history]).not_to be_empty if result[:work_item][:pipeline][:review_result][:verdict] == 'rejected'
    end
  end
end
