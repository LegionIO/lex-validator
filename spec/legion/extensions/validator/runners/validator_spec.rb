# frozen_string_literal: true

require 'support/native_candidate_project'

RSpec.describe Legion::Extensions::Validator::Runners::Validator do
  include_context 'a native candidate project'

  subject(:result) { described_class.validate(work_item: work_item) }

  let(:review) { result.dig(:work_item, :pipeline, :review_result) }

  it 'exposes only the existing validate operation' do
    expect(described_class.public_instance_methods(false)).to eq([:validate])
    expect(described_class.methods(false)).to be_empty
  end

  it 'validates the actual received candidate or keeps an unsupported receiver unassessed' do
    if native_contract
      expect(review).to include(success: true, status: :passed, verdict: 'approved')
      expect(result.dig(:work_item, :pipeline, :stage)).to eq('shipping')
      expect(review.dig(:verification, :implementation_ref)).to eq(work_item[:verification_binding][:implementation_ref])
      expect(native_launches).to eq(%w[rspec rubocop])
    else
      expect(result).to include(status: 'task.skipped')
      expect(review).to include(success: false, status: :unassessed)
      expect(native_launches).to be_empty
    end
    expect(work_item.dig(:pipeline, :stage)).to eq('implemented')
  end

  it 'preserves direct, args and serialized relationship caller shapes' do
    payload = { work_item: work_item }
    calls = [{ work_item: work_item }, { args: payload }, { results: Legion::JSON.dump(payload) }]
    calls.each do |arguments|
      receipt = described_class.validate(**arguments)
      expect(receipt.dig(:work_item, :pipeline, :review_result, :status)).to eq(native_contract ? :passed : :unassessed)
    end
  end

  it 'never upgrades an unbound legacy item using unrelated clean project evidence or caller claims' do
    work_item.delete(:verification_binding)
    work_item[:pipeline].merge!(verification: { success: true }, verified_sha: true)
    expect(result).to include(status: 'task.skipped')
    expect(review).to include(success: false, status: :unassessed, skip_reason: 'candidate binding required')
    expect(review.dig(:score, :aggregate)).to be_nil
    expect(native_launches).to be_empty
  end

  it 'retains existing disabled-check semantics without executing or fabricating evidence' do
    work_item[:config][:validation][:run_lint] = false
    expect(result).to include(status: 'task.skipped')
    expect(review).to include(status: :unassessed, success: false)
    expect(native_launches).to be_empty
  end

  it 'measures a supported PR candidate even when its optional PR evidence owner is unavailable' do
    hide_const('Legion::Extensions::Github::Client')
    work_item[:pipeline][:pr_number] = 7
    expect(result).to include(status: 'task.skipped')
    expect(review).to include(success: false, status: :unassessed, verdict: 'rejected')
    if native_contract
      expect(review.dig(:project_measurement, :status)).to eq(:passed)
      expect(review.dig(:project_measurement, :score, :aggregate)).to eq(1.0)
      expect(review[:project_measurement]).not_to have_key(:verdict)
      expect(native_launches).to eq(%w[rspec rubocop])
    else
      expect(native_launches).to be_empty
    end
  end

  context 'with a real failed check' do
    let(:native_failed) { true }

    it 'keeps measured corrective feedback and does not spend another round for missing evidence' do
      prior = [{ verdict: 'rejected', issues: ['Earlier observation'], round: 0 }]
      work_item[:pipeline][:feedback_history] = prior
      if native_contract
        expect(review).to include(success: false, status: :failed, verdict: 'rejected')
        expect(result.dig(:work_item, :pipeline, :feedback_history).size).to eq(2)
        expect(native_launches).to eq(%w[rspec rubocop])
      else
        expect(review[:status]).to eq(:unassessed)
        expect(result.dig(:work_item, :pipeline, :feedback_history)).to eq(prior)
      end
    end
  end

  context 'with requested adversarial review' do
    include_context 'a reviewer'

    before { work_item[:config][:validation][:adversarial_review] = true }

    it 'withholds candidate approval if source changes after the measured project checks' do
      allow(prompt).to receive(:structured) do
        File.binwrite(File.join(project, 'lib/sandbox.rb'), '# changed after measurement')
        { valid: true, data: approval }
      end
      expect(result).to include(status: 'task.skipped')
      expect(review).to include(success: false, status: :unassessed, verdict: 'rejected')
      expect(native_launches).to eq(native_contract ? %w[rspec rubocop] : [])
    end

    it 'reviews actual immutable baseline-to-candidate changes rather than the clean checkout HEAD diff' do
      if native_contract
        expect(review[:status]).to eq(:passed)
        expect(prompt).to have_received(:structured).with(
          hash_including(messages: [hash_including(content: include('-  TIMEOUT = 30', '+  TIMEOUT = 60'))])
        ).once
      else
        expect(review[:status]).to eq(:unassessed)
        expect(prompt).not_to have_received(:structured)
      end
    end
  end
end

RSpec.describe 'Native PR evidence at the existing validation boundary' do
  include_context 'a native candidate project'

  let(:reader_available) do
    defined?(Legion::Extensions::Github::Client) && Legion::Extensions::Github::Client.method_defined?(:pull_request_evidence)
  end
  let(:unresolved) { false }
  let(:pr_requests) { [] }

  def install_http_fixture(api_url: 'https://api.github.com', **)
    client = Legion::Extensions::Github::Client.new(token: 'fixture-token', api_url: api_url)
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      stub.post('/graphql') do |environment|
        pr_requests << environment.url.host
        request = Legion::JSON.load(environment.body)
        raise 'fixture received a mutation' if request[:query].include?('mutation')

        pull = {
          id: 'PR_fixture', number: 7, headRefOid: work_item[:verification_binding][:implementation_ref],
          baseRepository: { id: 'R_fixture', nameWithOwner: 'example/ruby' }, baseRefName: 'feature-base', baseRefOid: work_item[:base_ref],
          state: 'OPEN', isDraft: true, updatedAt: '2026-12-31T00:00:00Z', reviewDecision: nil,
          threadCount: { totalCount: unresolved ? 1 : 0 }, reviewCount: { totalCount: 0 },
          commits: { nodes: [{ commit: { oid: work_item[:verification_binding][:implementation_ref], statusCheckRollup: nil } }] }
        }
        if request[:query].include?('query PullRequestEvidence')
          page = { hasNextPage: false, endCursor: nil }
          threads = unresolved ? [{ id: 'THREAD_fixture', isResolved: false, isOutdated: true }] : []
          pull = pull.merge(threads: { totalCount: threads.size, nodes: threads, pageInfo: page },
                            reviews: { totalCount: 0, nodes: [], pageInfo: page })
        end
        body = { data: { repository: { nameWithOwner: 'example/ruby', pullRequest: pull } } }
        [200, { 'content-type' => 'application/json' }, Legion::JSON.dump(body)]
      end
    end
    allow(client).to receive(:connection).and_wrap_original do |original, **keywords|
      connection = original.call(**keywords)
      connection.builder.adapter :test, stubs
      connection
    end
    allow(Legion::Extensions::Github::Client).to receive(:new).with(no_args).and_return(client)
    stubs
  end

  it 'validates measured project requirements and original PR guards without inventing universal merge policy' do
    work_item[:pipeline][:pr_number] = 7
    stubs = install_http_fixture if reader_available
    result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
    review = result.dig(:work_item, :pipeline, :review_result)
    if native_contract && reader_available
      expect(review).to include(status: :passed, verdict: 'approved')
      expect(review[:pr_evidence]).to include(complete: true, draft: true, review_decision: nil, checks: nil)
      expect(result.dig(:work_item, :pipeline, :stage)).to eq('shipping')
      expect(native_launches).to eq(%w[rspec rubocop])
      stubs.verify_stubbed_calls
    else
      expect(review).to include(status: :unassessed, verdict: 'rejected')
    end
  end

  it 'preserves both standard public GitHub transport forms for the same verified repository' do
    install_http_fixture if reader_available
    pairs = [['https://github.com/example/ruby.git', 'git@github.com:example/ruby.git'],
             ['git@github.com:example/ruby.git', 'https://github.com/example/ruby.git']]
    pairs.each do |source, remote|
      work_item[:repo_url] = source
      work_item[:pipeline][:pr_number] = 7
      _output, _error, status = Open3.capture3('git', '-C', project, 'remote', 'set-url', 'origin', remote)
      expect(status.success?).to be(true)
      result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
      review = result.dig(:work_item, :pipeline, :review_result)
      expect(review[:status]).to eq(native_contract && reader_available ? :passed : :unassessed)
    end
  end

  it 'keeps missing, custom-host and unsupported source ports away from any PR provider' do
    sources = [nil, 'https://github.example/example/ruby.git', 'https://github.com:8443/example/ruby.git',
               'https://fixture-user@github.com/example/ruby.git']
    install_http_fixture if reader_available
    sources.each do |source|
      work_item[:repo_url] = source
      work_item[:pipeline][:pr_number] = 7
      result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
      review = result.dig(:work_item, :pipeline, :review_result)
      expect(review).to include(success: false, status: :unassessed, verdict: 'rejected')
      expect(review.dig(:project_measurement, :status)).to eq(:passed) if native_contract
    end
    expect(pr_requests).to be_empty
  end

  it 'requires an independently matched actual registered destination before public PR observation' do
    work_item[:pipeline][:pr_number] = 7
    _output, _error, status = Open3.capture3('git', '-C', project, 'remote', 'set-url', 'origin', 'https://github.example/example/ruby.git')
    expect(status.success?).to be(true)
    install_http_fixture if reader_available
    result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
    review = result.dig(:work_item, :pipeline, :review_result)
    expect(review).to include(status: :unassessed, verdict: 'rejected')
    expect(review.dig(:project_measurement, :status)).to eq(:passed) if native_contract
    expect(pr_requests).to be_empty
  end

  it 'does not replace a separately configured native client endpoint with a payload-derived public fallback' do
    work_item[:pipeline][:pr_number] = 7
    install_http_fixture(api_url: 'https://github.example/api/v3') if reader_available
    result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
    expect(result.dig(:work_item, :pipeline, :review_result)).to include(status: :unassessed, verdict: 'rejected')
    expect(pr_requests).to be_empty
  end

  context 'with unresolved native review feedback' do
    let(:unresolved) { true }

    it 'retains a measured pass but refuses validation even for an outdated unresolved thread' do
      work_item[:pipeline][:pr_number] = 7
      install_http_fixture if reader_available
      result = Legion::Extensions::Validator::Runners::Validator.validate(work_item: work_item)
      review = result.dig(:work_item, :pipeline, :review_result)
      if native_contract && reader_available
        expect(review).to include(success: false, status: :failed, verdict: 'rejected')
        expect(review.dig(:project_measurement, :status)).to eq(:passed)
        expect(result.dig(:work_item, :pipeline, :stage)).to eq('validated')
      else
        expect(review[:status]).to eq(:unassessed)
      end
    end
  end
end
