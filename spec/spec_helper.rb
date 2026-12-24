# frozen_string_literal: true

ENV['LEGION_DNS_BOOTSTRAP'] = 'false'

require 'bundler/setup'
require 'legion/extensions/validator'
require 'legion/llm/inference/response'

RSpec.configure do |config|
  config.example_status_persistence_file_path = '.rspec_status'
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |c| c.syntax = :expect }
end

RSpec.shared_context 'a verified Ruby project' do
  let(:suite) { { examples: 8, failures: 0, pending: 0, errors_outside_of_examples: 0, passed: true } }
  let(:lint) { { files: 7, offenses: 0, clean: true } }
  let(:verification) do
    {
      success: true,
      rspec:   { success: true, exit_code: 0, parsed: suite },
      rubocop: { success: true, exit_code: 0, parsed: lint }
    }
  end
end

RSpec.shared_context 'a configured project' do
  include_context 'a verified Ruby project'

  let(:project) { File.realpath(Dir.pwd) }
  let(:bundler) { stub_const('Legion::Extensions::Exec::Runners::Bundler', Module.new) }

  around do |example|
    Legion::Settings.with_overlay(extensions: { validator: { projects: { 'example/ruby': project } } }) { example.run }
  end

  before do
    allow(bundler).to receive(:verify_project).with(path: project).and_return(verification)
  end
end

RSpec.shared_context 'a reviewer' do
  let(:prompt) { Legion::LLM::Inference::Prompt }
  let(:approval) { { verdict: 'approve', confidence: 0.9, issues: [], summary: 'Looks good.' } }

  def response_for(review)
    Legion::LLM::Inference::Response.build(request_id: 'request', conversation_id: 'conversation',
                                           message: { content: Legion::JSON.dump(review) })
  end

  before do
    allow(prompt).to receive(:dispatch).and_return(response_for(approval))
  end
end
