# frozen_string_literal: true

# Only the full suite starts this isolated named-owner fixture. No actor or
# transport starts; the supplied report was produced by the real Exec adapter.
require 'legion'
require 'legion/data'
require 'legion/extensions/developer'
require 'legion/extensions/validator'
require 'legion/extensions/validator/runners/project'

module NativeProjectMeasurement
  extend self

  class Interrupted < StandardError; end

  def check(value:, **)
    raise 'native project measurement contract failed' unless value
  end

  def operation(source:, scenario:, **)
    result = {
      action: 'measure', destination: { function_id: 17 }, input_ref: 'measure-input', effect_receipt_ref: 'measure-effect',
      materials: ['verification-report'], verification_ref: 'verification-report', verification_digest: source[:digest],
      verification_expected: source[:expected], next_stage: 'results-1',
      outputs: {
        project_measurement: { reference: 'measurement-result', role: 'project_measurement', max_bytes: 65_536, expected_absence: true },
        next_input:          { reference: 'results-input', role: 'assignment', max_bytes: 65_536, expected_absence: true }
      }
    }
    unless scenario == 'held_next'
      result.delete(:next_stage)
      result[:outputs].delete(:next_input)
    end
    result
  end

  def prepare_assignment(source:, context:, scenario:, **)
    owner = Legion::Extensions::Developer::Helpers::ProjectRequest
    schema = Legion::Extensions::Developer::Helpers::ProjectSchema
    current = operation(source: source, scenario: scenario)
    request = {
      schema: 1, project_ref: source[:expected][:project_ref], request_ref: 'request-1', request_revision: 1, scope_ref: source[:expected][:scope_ref],
      request_kind: 'consequence', materials: [{ reference: 'verification-report', role: 'project_verification', byte_length: source[:bytes].bytesize,
                                               sha256: source[:digest] }],
      operations: { 'measure-1': current, 'results-1': { action: 'record', destination: { function_id: 18 }, input_ref: 'results-input',
                                                       effect_receipt_ref: 'results-effect', outputs: {} } }
    }
    saved = owner.record_request(project_ref: request[:project_ref], request_ref: request[:request_ref], revision: 1, request: request,
                                 expected_revision: nil, task_context: context,
                                 initial_materials: [{ reference: 'verification-report', role: 'project_verification', bytes: source[:bytes] }])
    check(value: saved[:success])
    row = Legion::Extensions::Developer::Data::Model::DeveloperRequest.reopen(invocation_ref: saved[:invocation_ref],
                                                                              invocation_digest: saved[:invocation_digest], task_context: context)
    assignment = current.except(:input_ref, :materials).merge(schema: 1, project_ref: request[:project_ref], request_ref: request[:request_ref],
                                                              request_revision: 1, request_digest: saved[:request_digest], scope_ref: request[:scope_ref],
                                                              operation_id: 'measure-1', output_scope: request[:scope_ref])
    bytes = schema.bytes(value: assignment)
    Legion::Extensions::Developer::Data::Model::DeveloperMaterial.commit(request: row, reference: 'measure-input', role: 'assignment', bytes: bytes,
                                                                         task_context: context)
    { scope_ref: request[:scope_ref], operation_id: 'measure-1', input_ref: 'measure-input', input_digest: schema.digest(bytes: bytes) }
  end

  def instrumentation(owner:, scenario:, observed:, **)
    TracePoint.new(:call, :return) do |event|
      if event.event == :call && event.self.equal?(Legion::Extensions::Validator::Helpers::QualityGate) && event.method_id == :measure
        observed[:measurements] += 1
      end
      next unless event.event == :return && event.self.equal?(owner) && !observed[:interrupted]

      value = event.return_value
      lost_ack = scenario == 'lost_ack' && event.method_id == :commit_material && value.is_a?(Hash) && value[:reference] == 'measurement-result'
      lost_completion = scenario == 'lost_completion' && event.method_id == :commit_effect && value.is_a?(Hash) && value[:state] == :completed
      next unless lost_ack || lost_completion

      observed[:interrupted] = true
      raise NativeProjectMeasurement::Interrupted
    end
  end

  def first_attempt(receiver:, arguments:, scenario:, **)
    receiver.measure(**arguments)
    check(value: %w[clean held_next].include?(scenario))
  rescue NativeProjectMeasurement::Interrupted
    check(value: %w[lost_ack lost_completion].include?(scenario))
  end

  def assert_result(result:, replay:, before:, scenario:, **)
    if scenario == 'held_next'
      check(value: result[:success] == false && result[:reason] == :next_binding_unavailable && result[:measurement_outcome] == 'passed')
      check(value: !result.key?(:next))
    else
      check(value: result[:success] && result[:status] == 'task.completed' && result[:outcome] == 'passed')
    end
    check(value: result == replay)
    check(value: result[:effect] == before[:receipt]) unless scenario == 'lost_ack'
  end

  def assert_material(owner:, arguments:, context:, result:, **)
    material = owner.read_material(scope_ref: arguments[:scope_ref], operation_id: arguments[:operation_id], reference: result[:measurement_ref],
                                   digest: result[:measurement_digest], role: 'project_measurement', task_context: context)
    check(value: material[:success] && Legion::JSON.load(material[:material]).dig(:score, :aggregate).is_a?(Float))
    check(value: result[:effect].dig(:payload, :effect, :kind) == 'material')
    check(value: result[:effect][:payload][:observed_result].keys.sort == %i[byte_length digest reference success])
    check(value: Legion::Extensions::Developer::Data::Model::DeveloperEffect.count == 1)
    check(value: Legion::Extensions::Developer::Data::Model::DeveloperMaterial.count == 3)
  end

  def exercise(arguments:, context:, scenario:, **)
    owner = Legion::Extensions::Developer::Helpers::ProjectRequest
    receiver = Legion::Extensions::Validator::Runners::Project
    observed = { measurements: 0, interrupted: false }
    trace = instrumentation(owner: owner, scenario: scenario, observed: observed)
    trace.enable
    first_attempt(receiver: receiver, arguments: arguments, scenario: scenario)
    trace.disable
    before = owner.effect(scope_ref: arguments[:scope_ref], operation_id: arguments[:operation_id], task_context: context)
    check(value: before[:state] == (scenario == 'lost_ack' ? :admitted : :completed))
    trace.enable
    recovered = receiver.measure(**arguments)
    replay = receiver.measure(**arguments)
    trace.disable
    assert_result(result: recovered, replay: replay, before: before, scenario: scenario)
    check(value: observed[:measurements] == 1)
    assert_material(owner: owner, arguments: arguments, context: context, result: recovered)
  ensure
    trace&.disable
  end

  def run(input_path:, database_path:, scenario:, **)
    source = Legion::JSON.load(File.binread(input_path))
    previous_data = Legion::Settings[:data]
    profile = { adapter: 'sqlite', connected: false, creds: { database: database_path }, max_connections: 2, dev_fallback: false,
                local: { enabled: false }, cache: { auto_enable: false, static_cache: false }, models: { loaded: false }, migrations: { ran: false } }
    Legion::Settings.loader.settings[:data] = Legion::Settings::DeepMerge.deep_merge(previous_data, profile)
    Legion::Data.setup_global
    Legion::Extensions::Developer.build_settings
    Legion::Extensions::Developer.build_data
    Legion::Data::Model::Tenant.create(tenant_id: 'tenant-a', name: 'Synthetic material fixture')
    context = { tenant_id: 'tenant-a', task_id: 8, parent_id: 3, master_id: 3, function_id: 17 }
    Thread.current[:legion_context] = context
    Legion::Settings.with_overlay(extensions: { developer: { custody: { enabled: true } } }) do
      arguments = prepare_assignment(source: source, context: context, scenario: scenario)
      exercise(arguments: arguments, context: context, scenario: scenario)
    end
    check(value: Legion::Extensions::Developer.instance_variable_get(:@actors).nil? && Legion::Settings[:transport][:connected] != true)
    puts 'native-project-material-replay-passed'
  ensure
    Legion::Data.shutdown
    Legion::Settings.loader.settings[:data] = previous_data
    Thread.current[:legion_context] = nil
  end
end

NativeProjectMeasurement.run(input_path: ARGV.fetch(0), database_path: ARGV.fetch(1), scenario: ARGV.fetch(2))
