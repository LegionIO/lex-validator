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
      action: 'measure', destination: { function_id: source.fetch(:current_function_id, 17) }, input_ref: 'measure-input', effect_receipt_ref: 'measure-effect',
      materials: ['verification-report'], verification_ref: 'verification-report', verification_digest: source[:digest],
      verification_expected: source[:expected], next_stage: 'results-1',
      outputs: {
        project_measurement: { reference: 'measurement-result', role: 'project_measurement', max_bytes: 65_536, expected_absence: true },
        next_input:          { reference: 'results-input', role: 'assignment', max_bytes: 65_536, expected_absence: true }
      }
    }
    unless %w[held_next next_success next_graph_changed].include?(scenario)
      result.delete(:next_stage)
      result[:outputs].delete(:next_input)
    end
    result
  end

  def prepare_assignment(source:, context:, scenario:, local: false, **)
    owner = local ? Legion::Extensions::Developer::Helpers::LocalProjectRequest : Legion::Extensions::Developer::Helpers::ProjectRequest
    schema = Legion::Extensions::Developer::Helpers::ProjectSchema
    current = operation(source: source, scenario: scenario)
    request = {
      schema: 1, project_ref: source[:expected][:project_ref], request_ref: 'request-1', request_revision: 1, scope_ref: source[:expected][:scope_ref],
      request_kind: 'consequence', materials: [{ reference: 'verification-report', role: 'project_verification', byte_length: source[:bytes].bytesize,
                                               sha256: source[:digest] }],
      operations: { 'measure-1': current, 'results-1': { action: 'record', destination: { function_id: source.fetch(:next_function_id, 18) },
                                                       input_ref: 'results-input',
                                                       effect_receipt_ref: 'results-effect', outputs: {} } }
    }
    request[:initial_assignment] = { operation_id: 'measure-1', max_bytes: 65_536 } if local
    saved = owner.record_request(project_ref: request[:project_ref], request_ref: request[:request_ref], revision: 1, request: request,
                                 expected_revision: nil, task_context: context,
                                 initial_materials: [{ reference: 'verification-report', role: 'project_verification', bytes: source[:bytes] }])
    check(value: saved[:success])
    if local
      committed = owner.commit_initial_assignment(project_ref: request[:project_ref], request_ref: request[:request_ref], task_context: context)
      check(value: committed[:success])
      return { arguments: committed.slice(:scope_ref, :operation_id, :input_ref, :input_digest), request: saved }
    end
    row = Legion::Extensions::Developer::Data::Model::DeveloperRequest.reopen(invocation_ref: saved[:invocation_ref],
                                                                              invocation_digest: saved[:invocation_digest], task_context: context)
    assignment = current.except(:input_ref, :materials).merge(schema: 1, project_ref: request[:project_ref], request_ref: request[:request_ref],
                                                              request_revision: 1, request_digest: saved[:request_digest], scope_ref: request[:scope_ref],
                                                              operation_id: 'measure-1', output_scope: request[:scope_ref])
    bytes = schema.bytes(value: assignment)
    Legion::Extensions::Developer::Data::Model::DeveloperMaterial.commit(request: row, reference: 'measure-input', role: 'assignment', bytes: bytes,
                                                                         task_context: context)
    { arguments: { scope_ref: request[:scope_ref], operation_id: 'measure-1', input_ref: 'measure-input', input_digest: schema.digest(bytes: bytes) },
      request:   saved }
  end

  def retained_graph(source:, **)
    require 'legion/extensions/tasker'
    require 'legion/extensions/tasker/runners/task_manager'
    extension = Legion::Data::Model::Extension.create(name: 'validator-fixture', namespace: 'Legion::Extensions::Validator', exchange: 'lex.validator')
    current = Legion::Data::Model::Runner.create(extension_id: extension.id, name: 'project', queue: 'project',
                                                 namespace: 'Legion::Extensions::Validator::Runners::Project')
    target = Legion::Data::Model::Runner.create(extension_id: extension.id, name: 'target', queue: 'target', namespace: 'Example::Target')
    trigger = Legion::Data::Model::Function.create(runner_id: current.id, name: 'measure')
    action = Legion::Data::Model::Function.create(runner_id: target.id, name: 'record')
    chain = Legion::Data::Model::Chain.create(name: 'validator.fixture')
    relationship = Legion::Data::Model::Relationship.create(chain_id: chain.id, trigger_id: trigger.id, action_id: action.id, allow_new_chains: false)
    source[:current_function_id] = trigger.id
    source[:next_function_id] = action.id
    { chain: chain, trigger: trigger, relationship: relationship }
  end

  def retained_task(prepared:, context:, graph:, **)
    manager = Legion::Extensions::Tasker::Runners::TaskManager
    chain = graph[:chain]
    revision = manager.graph_revision(chain_id: chain.id, tenant_id: context[:tenant_id])
    check(value: revision[:success])
    binding = { chain_id: chain.id, chain_name: chain[:name], root_function_id: graph[:trigger].id, scope_kind: 'project',
                scope_ref: prepared[:arguments][:scope_ref], tenant_id: context[:tenant_id], request_revision: prepared[:request][:request_revision],
                request_digest: prepared[:request][:request_digest], graph_revision: revision[:graph_revision] }
    root = Legion::Data::Model::Task.create(function_id: graph[:trigger].id, status: 'task.completed', tenant_id: context[:tenant_id],
                                            payload: Legion::JSON.dump({ entry_binding: binding }))
    task = Legion::Data::Model::Task.create(function_id: graph[:trigger].id, status: 'task.running', tenant_id: context[:tenant_id],
                                            parent_id: root.id, master_id: root.id, payload: Legion::JSON.dump({ entry_binding: binding }))
    context.merge!(task_id: task.id, parent_id: root.id, master_id: root.id, function_id: graph[:trigger].id, chain_id: chain.id, entry_binding: binding)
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
    check(value: %w[clean held_next next_success next_graph_changed].include?(scenario))
  rescue NativeProjectMeasurement::Interrupted
    check(value: %w[lost_ack lost_completion].include?(scenario))
  end

  def assert_result(result:, replay:, before:, scenario:, **)
    if scenario == 'held_next'
      check(value: result[:success] == false && %i[next_binding_unavailable
                                                   next_assignment_unavailable].include?(result[:reason]) && result[:measurement_outcome] == 'passed')
      check(value: !result.key?(:next))
    elsif scenario == 'next_graph_changed'
      check(value: result[:success] == false && result[:reason] == :graph_revision_mismatch && !result.key?(:next))
    else
      check(value: result[:success] && result[:status] == 'task.completed' && result[:outcome] == 'passed')
    end
    check(value: result == replay)
    check(value: result[:effect] == before[:receipt]) unless scenario == 'lost_ack'
  end

  def assert_material(owner:, arguments:, context:, result:, scenario:, local: false, **)
    material = owner.read_material(scope_ref: arguments[:scope_ref], operation_id: arguments[:operation_id], reference: result[:measurement_ref],
                                   digest: result[:measurement_digest], role: 'project_measurement', task_context: context)
    check(value: material[:success] && Legion::JSON.load(material[:material]).dig(:score, :aggregate).is_a?(Float))
    check(value: result[:effect].dig(:payload, :effect, :kind) == 'material')
    check(value: result[:effect][:payload][:observed_result].keys.sort == %i[byte_length digest reference success])
    if local
      check(value: Legion::Data::Model::Local::Developer::Effect.on.count == 1)
      check(value: Legion::Data::Model::Local::Developer::Material.on.count == 3)
      check(value: result[:effect].dig(:payload, :request).keys.sort == %i[project_ref request_digest request_ref request_revision scope_ref])
      check(value: result[:effect].dig(:payload, :effect).keys.sort == %i[identity kind task_id])
    else
      check(value: Legion::Extensions::Developer::Data::Model::DeveloperEffect.count == 1)
      check(value: Legion::Extensions::Developer::Data::Model::DeveloperMaterial.count == (scenario.start_with?('next_') ? 4 : 3))
    end
  end

  def exercise(arguments:, context:, scenario:, graph: nil, local: false, **)
    owner = local ? Legion::Extensions::Developer::Helpers::LocalProjectRequest : Legion::Extensions::Developer::Helpers::ProjectRequest
    receiver = Legion::Extensions::Validator::Runners::Project
    observed = { measurements: 0, interrupted: false }
    trace = instrumentation(owner: owner, scenario: scenario, observed: observed)
    trace.enable
    first_attempt(receiver: receiver, arguments: arguments, scenario: scenario)
    trace.disable
    before = owner.effect(scope_ref: arguments[:scope_ref], operation_id: arguments[:operation_id], task_context: context)
    check(value: before[:state] == (scenario == 'lost_ack' ? :admitted : :completed))
    graph[:relationship].update(active: false) if scenario == 'next_graph_changed'
    trace.enable
    recovered = receiver.measure(**arguments)
    replay = receiver.measure(**arguments)
    trace.disable
    assert_result(result: recovered, replay: replay, before: before, scenario: scenario)
    check(value: observed[:measurements] == 1)
    assert_material(owner: owner, arguments: arguments, context: context, result: recovered, scenario: scenario, local: local)
    assert_next(owner: owner, arguments: arguments, context: context, result: recovered) if scenario == 'next_success'
  ensure
    trace&.disable
  end

  def assert_next(owner:, arguments:, context:, result:, **)
    following = result.fetch(:next)
    material = owner.read_material(scope_ref: arguments[:scope_ref], operation_id: arguments[:operation_id], reference: following[:input_ref],
                                   digest: following[:input_digest], role: 'assignment', task_context: context)
    check(value: material[:success])
    assignment = Legion::JSON.load(material[:material])
    check(value: following[:operation_id] == 'results-1' && assignment[:predecessor_effect_ref] == result[:effect][:reference] &&
                 assignment[:predecessor_effect_digest] == result[:effect][:digest])
    check(value: assignment[:measurement_ref] == result[:measurement_ref] && assignment[:measurement_digest] == result[:measurement_digest])
    check(value: Legion::Extensions::Developer::Helpers::ProjectSchema.bytes(value: assignment).b == material[:material].b)
    task = Legion::Data::Model::Task[context[:task_id]]
    current = Legion::Data::Model::Function[context[:function_id]]
    target = Legion::Data::Model::Function[assignment.dig(:destination, :function_id)]
    check(value: task[:function_id] == current.id && current[:name] == 'measure' && target[:name] == 'record')
    check(value: current.runner[:namespace] == 'Legion::Extensions::Validator::Runners::Project')
    check(value: Legion::Data::Model::Task.count == 2)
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
    graph = retained_graph(source: source) if scenario.start_with?('next_')
    context = { tenant_id: 'tenant-a', task_id: 8, parent_id: 3, master_id: 3, function_id: source.fetch(:current_function_id, 17) }
    Thread.current[:legion_context] = context
    Legion::Settings.with_overlay(extensions: { developer: { custody: { enabled: true } } }) do
      prepared = prepare_assignment(source: source, context: context, scenario: scenario)
      retained_task(prepared: prepared, context: context, graph: graph) if graph
      exercise(arguments: prepared[:arguments], context: context, scenario: scenario, graph: graph)
    end
    check(value: Legion::Extensions::Developer.instance_variable_get(:@actors).nil? && Legion::Settings[:transport][:connected] != true)
    puts "native-project-material-replay-passed:#{scenario}"
  ensure
    Legion::Data.shutdown
    Legion::Settings.loader.settings[:data] = previous_data
    Thread.current[:legion_context] = nil
  end

  def run_local(input_path:, database_path:, scenario:, **)
    require 'legion/extensions/developer/helpers/local_project_request'
    source = Legion::JSON.load(File.binread(input_path))
    Legion::Extensions::Developer.build_settings
    Legion::Data::Local.setup(database: database_path)
    context = { task_id: 8, function_id: 17, principal_id: 'fixture-owner', principal_type: :human,
                principal_source: :process, operation_owner: :process }
    Thread.current[:legion_context] = context
    Legion::Settings.with_overlay(extensions: { developer: { custody: { enabled: false, local_enabled: true } } }) do
      phase = scenario.delete_prefix('local_')
      prepared = prepare_assignment(source: source, context: context, scenario: phase, local: true)
      exercise(arguments: prepared[:arguments], context: context, scenario: phase, local: true)
      Thread.current[:legion_context] = context.merge(principal_id: 'another-owner')
      refused = Legion::Extensions::Validator::Runners::Project.measure(**prepared[:arguments])
      check(value: refused[:success] == false && !refused.key?(:measurement_ref))
      check(value: Legion::Data::Model::Local::Developer::Effect.on.count == 1)
    end
    check(value: Legion::Settings[:transport][:connected] != true)
    puts "native-project-material-replay-passed:#{scenario}"
  ensure
    Legion::Data::Local.shutdown
    Thread.current[:legion_context] = nil
  end
end

arguments = { input_path: ARGV.fetch(0), database_path: ARGV.fetch(1), scenario: ARGV.fetch(2) }
if arguments[:scenario].start_with?('local_')
  NativeProjectMeasurement.run_local(**arguments)
else
  NativeProjectMeasurement.run(**arguments)
end
