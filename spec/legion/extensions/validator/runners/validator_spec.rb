# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Runners::Validator do
  include_context 'a configured project'

  subject(:result) { described_class.validate(work_item: work_item) }

  let(:review) { result.dig(:work_item, :pipeline, :review_result) }
  let(:validation) { { enabled: true, run_tests: true, run_lint: true, security_scan: false, adversarial_review: false } }
  let(:file) { 'lib/legion/extensions/validator/version.rb' }
  let(:work_item) do
    {
      work_item_id: 'validation-1',
      title:        'Update the version',
      repo:         { owner: 'example', name: 'ruby', language: 'ruby' },
      config:       { implementation: { validators: 2 }, validation: validation },
      pipeline:     { stage: 'implemented', trace: [{ stage: 'developer' }], changes: [file], attempt: 2, feedback_history: [] }
    }
  end

  it 'keeps project execution local and exposes only validate as a runner operation' do
    expect(Legion::Extensions::Validator.remote_invocable?).to be(false)
    expect(Legion::Extensions::Validator.mcp_tools?).to be(false)
    expect(described_class.public_instance_methods(false)).to eq([:validate])
    expect(described_class.methods(false)).to be_empty
    expect(described_class.skip_routes).to eq([:validate])
  end

  it 'obtains a single fresh report and preserves the pipeline without mutating the input' do
    expect(review).to include(success: true, status: :passed, verdict: 'approved', issues: [])
    expect(result[:success]).to be(true)
    expect(result.dig(:work_item, :pipeline, :stage)).to eq('shipping')
    expect(result.dig(:work_item, :pipeline, :trace).map { |entry| entry[:stage] }).to eq(%w[developer validator])
    expect(work_item.dig(:pipeline, :stage)).to eq('implemented')
    expect(work_item.dig(:pipeline, :trace).size).to eq(1)
    expect(bundler).to have_received(:verify_project).once
  end

  it 'supports JSON relationship results and direct args' do
    payload = { work_item: work_item }
    from_results = described_class.validate(results: Legion::JSON.dump(payload))
    from_args = described_class.validate(args: payload)
    expect(from_results.dig(:work_item, :pipeline, :review_result)).to eq(from_args.dig(:work_item, :pipeline, :review_result))
  end

  it 'ignores supplied paths, reports and scores' do
    work_item[:repo][:name] = 'unknown'
    work_item[:pipeline].merge!(worktree_path: project, verification: verification, review_result: { verdict: 'approved' })
    response = described_class.validate(work_item: work_item, path: project, verification: verification, score: 1.0)
    expect(response.dig(:work_item, :pipeline, :review_result)).to include(success: false, status: :unassessed, verdict: 'rejected')
    expect(bundler).not_to have_received(:verify_project)
  end

  it 'requires explicit operator approval for the repository owner' do
    work_item[:repo][:owner] = 'another'
    expect(review[:status]).to eq(:unassessed)
    expect(bundler).not_to have_received(:verify_project)
  end

  it 'sends a score below the cutoff to corrective feedback even when it rounds up to the threshold' do
    suite.merge!(examples: 202, pending: 81)
    expect(review).to include(status: :failed, verdict: 'rejected', success: false)
    expect(review.dig(:score, :aggregate)).to be < 0.8
    expect(result[:success]).to be(true)
    expect(result.dig(:work_item, :pipeline, :stage)).to eq('validated')
    expect(result.dig(:work_item, :pipeline, :feedback_history).size).to eq(1)
  end

  it 'returns actual failing check counts and appends an unsuccessful feedback round' do
    lint.merge!(offenses: 1, clean: false)
    verification[:rubocop].merge!(success: false, exit_code: 1)
    verification[:success] = false
    expect(review).to include(success: false, verdict: 'rejected', status: :failed)
    expect(result[:success]).to be(true)
    expect(result).not_to include(status: 'task.skipped')
    expect(result.dig(:work_item, :pipeline, :stage)).to eq('validated')
    expect(review.dig(:checks, :rubocop, :parsed, :offenses)).to eq(1)
    expect(result.dig(:work_item, :pipeline, :feedback_history)).to eq([{ verdict: 'rejected', issues: review[:issues], round: 2 }])
    expect(work_item.dig(:pipeline, :feedback_history)).to be_empty
  end

  %i[enabled run_tests run_lint].each do |flag|
    it "leaves validation unassessed with #{flag} disabled" do
      validation[flag] = false
      expect(result).to include(success: true, status: 'task.skipped')
      expect(review).to include(success: false, status: :unassessed, verdict: 'rejected', measured_dimensions: [])
      expect(result.dig(:work_item, :pipeline, :stage)).to eq('validated')
      expect(review.dig(:score, :aggregate)).to be_nil
      expect(review[:skip_reason]).not_to be_empty
      expect(bundler).not_to have_received(:verify_project)
    end
  end

  it 'cannot vouch for an external PR with local evidence alone' do
    work_item[:pipeline].merge!(pr_number: 1, review_threads: [], verified_sha: true)
    expect(result).to include(success: true, status: 'task.skipped')
    expect(review).to include(status: :unassessed, verdict: 'rejected', skip_reason: 'pr verification unavailable')
    expect(bundler).not_to have_received(:verify_project)
  end

  it 'preserves earlier feedback without spending another round on an empty suite' do
    prior = [{ verdict: 'rejected', issues: ['Previous failed check'], round: 1 }]
    work_item[:pipeline][:feedback_history] = prior
    suite[:examples] = 0
    receipt = described_class.validate(results: Legion::JSON.dump({ work_item: work_item }), task_id: 7)
    expect(receipt).to include(success: true, status: 'task.skipped')
    pipeline = receipt.dig(:work_item, :pipeline)
    expect(pipeline).to include(stage: 'validated', attempt: 2, feedback_history: prior)
    expect(pipeline[:review_result]).to include(success: false, status: :unassessed, verdict: 'rejected')
    expect(pipeline[:trace].last[:stage]).to eq('validator')
    expect(bundler).to have_received(:verify_project).once
  end

  it 'rejects invalid validation configuration without launching any checks' do
    validation[:adversarial_review] = 'false'
    expect(review).to include(status: :unassessed, skip_reason: 'invalid validation config')
    expect(bundler).not_to have_received(:verify_project)
  end

  it 'rejects a requested but unevaluated scan' do
    validation[:security_scan] = true
    work_item[:pipeline][:changes] = []
    expect(result).to include(status: 'task.skipped')
    expect(review).to include(success: false, verdict: 'rejected', status: :unassessed)
    expect(review.dig(:score, :security)).to be_nil
  end

  it 'rejects a real finding even if the weighted score meets the threshold' do
    validation[:security_scan] = true
    plugin = stub_const('Legion::Extensions::Eval::Evaluators::SecurityEvaluator', Class.new)
    allow(plugin).to receive(:new).and_return(double(check: { passed: false, flagged: [{ line: 1, pattern: :example }] }))
    expect(review).to include(success: false, verdict: 'rejected', status: :failed)
    expect(review.dig(:score, :security)).to eq(0.0)
    expect(review.dig(:score, :aggregate)).to be > 0.8
  end

  context 'with adversarial review' do
    include_context 'a reviewer'

    let(:git) { stub_const('Legion::Extensions::Exec::Runners::Git', Module.new) }
    let(:diff) { { success: true, truncated: false, stdout: '+ revised version' } }

    before do
      validation[:adversarial_review] = true
      allow(git).to receive(:diff).with(path: project, files: [file], ref: 'HEAD').and_return(diff)
    end

    it 'requests reviewers using the actual local diff' do
      expect(review).to include(success: true, verdict: 'approved')
      expect(review.dig(:score, :quality)).to eq(1.0)
      expect(prompt).to have_received(:structured).with(hash_including(messages: [hash_including(content: include('+ revised version'))])).twice
    end

    it 'does not review truncated diffs or accept caller-provided diffs' do
      diff[:truncated] = true
      work_item[:pipeline][:diff] = 'proposed'
      expect(review).to include(status: :unassessed, verdict: 'rejected')
      expect(review.dig(:score, :quality)).to be_nil
      expect(prompt).not_to have_received(:structured)
    end

    it 'cannot override a dissent with a passing score' do
      allow(prompt).to receive(:structured).and_return(response_for(approval.merge(verdict: 'reject', issues: ['Missing coverage'])))
      expect(review).to include(success: false, verdict: 'rejected', status: :failed)
      expect(review[:merged_feedback]).to include('Missing coverage')
    end
  end
end
