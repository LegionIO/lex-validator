# frozen_string_literal: true

require 'support/native_host'
require 'legion/extensions/validator/runners/project'
require 'legion/extensions/validator/actors/project'

RSpec.describe Legion::Extensions::Validator::Runners::Project do
  let(:arguments) { { scope_ref: 'scope-1', operation_id: 'measure-1', input_ref: 'measurement-input', input_digest: 'a' * 64 } }

  it 'registers only the defined four-reference operation with native metadata' do
    builder = Object.new.extend(Legion::Extensions::Builder::Runners)
    builder.instance_variable_set(:@runners, { project: { class_methods: {} } })
    builder.populate_runner_methods(:project, described_class)
    expect(builder.runners[:project][:class_methods].keys).to eq([:measure])
    expect(described_class.public_instance_methods(false)).to eq([:measure])
    definition = described_class.definition_for(:measure)
    expect(definition).to include(remote_invocable: true, mcp_exposed: false, idempotent: true)
    expect(definition[:inputs].keys).to eq(%i[scope_ref operation_id input_ref input_digest])
    expect(Legion::Extensions::Validator::Actor::Project.superclass).to eq(Legion::Extensions::Actors::Subscription)
  end

  it 'declines unavailable optional custody without executing local verification' do
    allow(Gem).to receive(:loaded_specs).and_return(Gem.loaded_specs.except('lex-developer'))
    allow(Gem::Specification).to receive(:find_all_by_name).with('lex-developer', '>= 0.1.8').and_return([])
    allow(Legion::Extensions::Validator::Helpers::TestRunner).to receive(:verify_project)
    result = described_class.measure(**arguments)
    expect(result).to include(arguments.merge(success: false, status: 'task.failed', outcome: 'declined', reason: :custody_unavailable))
    expect(Legion::Extensions::Validator::Helpers::TestRunner).not_to have_received(:verify_project)
  end

  it 'rejects invalid reference values without invoking managed custody' do
    result = described_class.measure(**arguments, operation_id: nil)
    expect(result).to include(success: false, status: 'task.failed', outcome: 'declined', reason: :invalid_reference)
  end
end
