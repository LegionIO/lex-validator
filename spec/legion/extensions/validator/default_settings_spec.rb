# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator do
  let(:loader) { Legion::Settings::Loader.new }

  around do |example|
    previous = Legion::Settings.loader
    Legion::Settings.loader = loader
    example.run
  ensure
    Legion::Settings.loader = previous
  end

  def initialize_settings(legacy: {}, explicit: {}, **)
    loader.settings[:fleet] = legacy
    loader.settings[:extensions] = { validator: explicit }
    loader.load_module_settings(extensions: { validator: described_class.default_settings })
  end

  it 'retains its documented defaults without Fleet configuration' do
    initialize_settings
    policy = Legion::Settings[:extensions][:validator]
    expect(policy).to include(quality_gate_threshold: 0.8, validator_timeout_seconds: 120)
    expect(policy[:quality_weights]).to eq(completeness: 0.35, correctness: 0.35, quality: 0.20, security: 0.10)
  end

  it 'preserves the configured Fleet threshold, partial weights and actual reviewer wait bound' do
    initialize_settings(legacy: { validation: { quality_gate_threshold: 0.9, quality_weights: { completeness: 0.75, correctness: 0.25 } },
                                  llm:        { validator_timeout_seconds: 7 } })
    gate = Legion::Extensions::Validator::Helpers::QualityGate
    expect(gate.passing?(score: { aggregate: 0.85 })).to be(false)
    expect(gate.score(completeness: 0.0, correctness: 1.0, quality: nil, security: nil)[:aggregate]).to eq(0.25)
    future = instance_double(Concurrent::Future, value: nil, rejected?: false)
    allow(Concurrent::Future).to receive(:execute).and_return(future)
    Legion::Extensions::Validator::Helpers::ReviewOrchestrator.review(work_item: {}, diff: '+ code', k: 1)
    expect(future).to have_received(:value).with(a_value_between(0, 7))
  end

  it 'gives explicit native extension values precedence, including values equal to defaults' do
    initialize_settings(legacy:   { validation: { quality_gate_threshold: 0.9, quality_weights: { completeness: 0.75, correctness: 0.25 } },
                                    llm:        { validator_timeout_seconds: 7 } },
                        explicit: { quality_gate_threshold: 0.8, quality_weights: { completeness: 0.25, correctness: 0.75 },
                                    validator_timeout_seconds: 3 })
    gate = Legion::Extensions::Validator::Helpers::QualityGate
    expect(gate.passing?(score: { aggregate: 0.85 })).to be(true)
    expect(gate.score(completeness: 0.0, correctness: 1.0, quality: nil, security: nil)[:aggregate]).to eq(0.75)
    expect(Legion::Settings[:extensions][:validator][:validator_timeout_seconds]).to eq(3)
  end

  it 'preserves valid zero values from the old configuration' do
    initialize_settings(legacy: { validation: { quality_gate_threshold: 0, quality_weights: { completeness: 0 } },
                                  llm:        { validator_timeout_seconds: 0 } })
    policy = Legion::Settings[:extensions][:validator]
    expect(policy).to include(quality_gate_threshold: 0, validator_timeout_seconds: 0)
    expect(policy[:quality_weights][:completeness]).to eq(0)
  end

  it 'keeps Project actor admission dormant without changing delivery location' do
    initialize_settings
    expect(Legion::Settings[:extensions][:validator].dig(:runners, :project)).to include(enabled: false, remote_invocable: true)
    expect(described_class.data_required?).to be(false)
  end

  it 'uses explicitly configured Project admission for Data preflight before defaults merge' do
    loader.settings[:extensions] = {}
    expect(described_class.data_required?).to be(false)
    loader.settings[:extensions] = { validator: { runners: { project: { enabled: true, remote_invocable: false } } } }
    expect(described_class.data_required?).to be(true)
    initialize_settings(explicit: { runners: { project: { enabled: false } } })
    expect(described_class.data_required?).to be(false)
  end
end
