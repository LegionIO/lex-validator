# frozen_string_literal: true

require 'digest'
require 'legion/extensions/validator/helpers/test_runner'
require 'legion/extensions/validator/helpers/quality_gate'

module Legion
  module Extensions
    module Validator
      module Helpers
        # Reads supplied native reports; only the declared material owner writes effects.
        class ProjectMeasurement
          include Legion::Extensions::Helpers::Lex

          MINIMUM_DEVELOPER_VERSION = '0.1.8'
          MINIMUM_LOCAL_DEVELOPER_VERSION = '0.1.15'
          MINIMUM_TASKER_VERSION = '0.4.17'

          def initialize(scope_ref:, operation_id:, input_ref:, input_digest:, **)
            @arguments = { scope_ref: scope_ref, operation_id: operation_id, input_ref: input_ref, input_digest: input_digest }
          end

          def call(**)
            return declined(reason: :invalid_reference) unless @arguments.values.all? { |value| value.is_a?(String) && !value.empty? }

            @task_context = Legion::Context.current_task_context
            return declined(reason: :custody_unavailable) unless load_custody

            perform
          end

          def load_custody(**)
            specification = Gem.loaded_specs['lex-developer'] || Gem::Specification.find_all_by_name('lex-developer',
                                                                                                     ">= #{MINIMUM_DEVELOPER_VERSION}").max_by(&:version)
            return false unless specification && specification.version >= Gem::Version.new(MINIMUM_DEVELOPER_VERSION)

            require 'legion/extensions/developer/helpers/project_request'
            @owner = Legion::Extensions::Developer::Helpers::ProjectRequest
            @local_custody = false
            if specification.version >= Gem::Version.new(MINIMUM_LOCAL_DEVELOPER_VERSION)
              require 'legion/extensions/developer/helpers/local_project_request'
              @local_custody = Legion::Extensions::Developer::Helpers::LocalProjectRequest.local_candidate?(task_context: @task_context)
              @owner = Legion::Extensions::Developer::Helpers::LocalProjectRequest if @local_custody
            end
            true
          rescue LoadError => e
            handle_exception(e, level: :warn, operation: :validator_project_custody)
            false
          end

          def perform(**)
            resolve_operation
            @prior = @owner.effect(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], task_context: @task_context)
            @owner.reject!(reason: @prior[:reason]) unless @prior[:success]
            acknowledgement = @prior[:state] == :absent ? publish_measurement : recover_acknowledgement
            validate_acknowledgement(acknowledgement: acknowledgement)
            submit_material_effect(acknowledgement: acknowledgement) unless @prior[:state] == :completed
            @acknowledgement = acknowledgement
            measurement = @measurement = read_measurement(acknowledgement: acknowledgement)
            complete_material_effect(acknowledgement: acknowledgement) unless @prior[:state] == :completed
            result = @arguments.merge(success: true, status: 'task.completed', outcome: measurement[:status],
                                      measurement_ref: acknowledgement[:reference], measurement_digest: acknowledgement[:digest], effect: @prior[:receipt])
            successor = commit_next(acknowledgement: acknowledgement)
            result[:next] = successor if successor
            log.info "[validator] action=project_measurement_complete outcome=#{measurement[:status]}"
            result
          rescue Legion::Extensions::Developer::Helpers::ProjectSchema::Invalid => e
            handle_exception(e, level: :warn, operation: :validator_project_measurement)
            declined(reason: e.reason)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :validator_project_measurement)
            declined(reason: :invalid_report_material)
          end

          def resolve_operation(**)
            resolved = @owner.resolve_assignment(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id],
                                                 input_ref: @arguments[:input_ref], input_digest: @arguments[:input_digest],
                                                 action: 'measure', task_context: @task_context)
            @owner.reject!(reason: resolved[:reason]) unless resolved[:success]
            @assignment = resolved.fetch(:assignment)
            @slot = @assignment.dig(:outputs, :project_measurement)
            @owner.reject! unless @slot.is_a?(Hash) && @slot[:role] == 'project_measurement'
            @expected = @assignment[:verification_expected]
            valid = @expected.is_a?(Hash) && Legion::Extensions::Validator::Helpers::TestRunner::REPORT_IDENTITY_KEYS.all? do |key|
              @expected[key].is_a?(String) && !@expected[key].empty?
            end
            @owner.reject! unless valid && @expected[:project_ref] == @assignment[:project_ref] && @expected[:scope_ref] == @arguments[:scope_ref]
          end

          def publish_measurement(**)
            @published_bytes = json_dump(measurement_document)
            admission = @owner.commit_effect(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id],
                                             input_digest: @arguments[:input_digest],
                                             expected_state: :absent, state: :admitted, payload: evidence(acknowledgement: nil), task_context: @task_context)
            @owner.reject!(reason: admission[:reason]) unless admission[:success]
            @prior = admission
            @owner.commit_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], role: 'project_measurement',
                                   bytes: @published_bytes, expected_absence: @slot[:expected_absence], task_context: @task_context)
          end

          def recover_acknowledgement(**)
            @owner.reject!(reason: :effect_state_unavailable) unless %i[admitted submitted uncertain completed].include?(@prior[:state])
            receipt = @prior[:receipt]
            return receipt[:payload][:observed_result] if receipt

            reopened = @owner.read_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], reference: @slot[:reference],
                                            digest: nil, role: 'project_measurement', task_context: @task_context)
            @owner.reject!(reason: :material_publication_uncertain) unless reopened[:success]
            reopened.slice(:success, :reference, :digest, :byte_length)
          end

          def validate_acknowledgement(acknowledgement:, **)
            @owner.reject!(reason: acknowledgement[:reason] || :material_publication_uncertain) unless acknowledgement[:success] == true
            valid = acknowledgement[:reference] == @slot[:reference] && acknowledgement[:digest].is_a?(String) &&
                    acknowledgement[:digest].match?(/\A[0-9a-f]{64}\z/) && acknowledgement[:byte_length].is_a?(Integer) && acknowledgement[:byte_length] >= 0
            @owner.reject!(reason: :effect_conflict) unless valid
          end

          def submit_material_effect(acknowledgement:, **)
            return if @prior[:state] == :submitted

            change_effect(state: :submitted, acknowledgement: acknowledgement)
          end

          def complete_material_effect(acknowledgement:, **)
            original = @prior[:receipt]
            change_effect(state: :completed, acknowledgement: acknowledgement)
            valid = if @local_custody
                      @prior[:receipt]&.dig(:payload, :observed_result) == acknowledgement
                    else
                      @prior[:receipt] == original
                    end
            @owner.reject!(reason: :effect_conflict) unless valid
          end

          def change_effect(state:, acknowledgement:, **)
            changed = @owner.commit_effect(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], input_digest: @arguments[:input_digest],
                                           expected_state: @prior[:state], state: state, payload: evidence(acknowledgement: acknowledgement),
                                           expected_generation: @prior[:generation], expected_receipt_digest: @prior[:transition_digest],
                                           task_context: @task_context)
            @owner.reject!(reason: changed[:reason]) unless changed[:success]
            @prior = changed
          end

          def evidence(acknowledgement:, **)
            request = {
              project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref],
              request_revision: @assignment[:request_revision], request_digest: @assignment[:request_digest]
            }
            effect = { kind: 'material', identity: acknowledgement&.dig(:reference), task_id: @task_context[:task_id] }
            if @local_custody
              request[:scope_ref] = @arguments[:scope_ref]
            else
              request[:tenant_id] = @task_context[:tenant_id]
              effect[:root_task_id] = @task_context[:master_id] || @task_context[:task_id]
            end
            {
              schema: 1, action: @assignment[:action], destination: @assignment[:destination],
              request: request,
              input: { reference: @arguments[:input_ref], digest: @arguments[:input_digest] },
              effect: effect,
              observed_result: acknowledgement ? acknowledgement.slice(:success, :reference, :digest, :byte_length) : {}
            }
          end

          def measurement_document(**)
            verification = verification_report
            measured = Legion::Extensions::Validator::Helpers::QualityGate.measure(
              verification: verification, security: optional_report(kind: :security), review: optional_report(kind: :review)
            )
            {
              schema_version: 2, claim: 'project_verification', project_ref: @assignment[:project_ref],
              implementation_ref: @expected[:implementation_ref], source_set_digest: @expected[:source_set_digest],
              check_contract_ref: @expected[:check_contract_ref], check_contract_digest: @expected[:check_contract_digest],
              verification_ref: @assignment[:verification_ref], verification_digest: @assignment[:verification_digest],
              verification_operation_id: @expected[:operation_id], report_digest: @expected[:report_digest],
              execution_refs: @expected[:execution_refs], checks: measured[:checks], score: measured[:score],
              measured_dimensions: measured[:measured_dimensions], status: measured[:status].to_s, verdict: measured[:verdict],
              reason: measured[:issues].join('; ')
            }
          end

          def verification_report(**)
            reference = @assignment[:verification_ref]
            digest = @assignment[:verification_digest]
            return { success: false, status: :unassessed, error: :missing_verification_reference } unless reference.is_a?(String) && digest.is_a?(String)

            material = @owner.read_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], reference: reference,
                                            digest: digest, role: 'project_verification', task_context: @task_context)
            return { success: false, status: :unassessed, error: material[:reason] } unless material[:success]

            expected = @expected.merge(material_bytes: material[:material], material_digest: digest)
            Legion::Extensions::Validator::Helpers::TestRunner.verify_report(verification: json_load(material[:material]), expected: expected)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :validator_project_report)
            { success: false, status: :unassessed, error: :invalid_report_material }
          end

          def optional_report(kind:, **)
            reference = @assignment[:"#{kind}_ref"]
            digest = @assignment[:"#{kind}_digest"]
            return if reference.nil? && digest.nil?
            return { success: false, status: :unassessed, error: :missing_optional_report } unless reference.is_a?(String) && digest.is_a?(String)

            material = @owner.read_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], reference: reference,
                                            digest: digest, role: kind.to_s, task_context: @task_context)
            return { success: false, status: :unassessed, error: material[:reason] } unless material[:success]

            report = json_load(material[:material])
            return { success: false, status: :unassessed, error: :invalid_optional_report } unless report.is_a?(Hash)

            statuses = { 'passed' => :passed, 'failed' => :failed, 'unassessed' => :unassessed }
            report.merge(status: statuses.fetch(report[:status], report[:status]))
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :validator_optional_report)
            { success: false, status: :unassessed, error: :invalid_report_material }
          end

          def read_measurement(acknowledgement:, **)
            material = @owner.read_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], reference: acknowledgement[:reference],
                                            digest: acknowledgement[:digest], role: 'project_measurement', task_context: @task_context)
            @owner.reject!(reason: material[:reason]) unless material[:success]
            bytes = material[:material]
            unless bytes.is_a?(String) && bytes.bytesize == acknowledgement[:byte_length] && Digest::SHA256.hexdigest(bytes) == acknowledgement[:digest]
              @owner.reject!(reason: :digest_mismatch)
            end
            @owner.reject!(reason: :digest_mismatch) if @published_bytes && bytes.b != @published_bytes.b
            measurement = json_load(bytes)
            expected = @expected.slice(:implementation_ref, :source_set_digest, :check_contract_ref, :check_contract_digest, :execution_refs, :report_digest)
                                .merge(project_ref: @assignment[:project_ref], verification_ref: @assignment[:verification_ref],
                                       verification_digest: @assignment[:verification_digest], verification_operation_id: @expected[:operation_id])
            unless measurement.is_a?(Hash) && measurement[:schema_version] == 2 && measurement[:claim] == 'project_verification' &&
                   %w[passed failed unassessed].include?(measurement[:status]) && expected.all? { |key, value| measurement[key] == value }
              @owner.reject!(reason: :effect_conflict)
            end
            measurement
          end

          def prepare_next(**)
            stage = @assignment[:next_stage]
            slot = @assignment.dig(:outputs, :next_input)
            return if stage.nil? && slot.nil?

            @owner.reject!(reason: :next_binding_unavailable) if @local_custody
            unless stage.is_a?(String) && stage != @arguments[:operation_id] && slot.is_a?(Hash) && slot[:role] == 'assignment'
              @owner.reject!(reason: :invalid_manifest)
            end
            original = @owner.resolve_request(project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref], task_context: @task_context)
            @owner.reject!(reason: original[:reason]) unless original[:success]
            unless original[:request_revision] == @assignment[:request_revision] && original[:request_digest] == @assignment[:request_digest]
              @owner.reject!(reason: :request_revision_mismatch)
            end
            @request = original[:request]
            @next_operation = @request.fetch(:operations)[stage.to_sym]
            @owner.reject! unless @next_operation.is_a?(Hash) && @next_operation[:input_ref] == slot[:reference]
            verify_next_assignment
            @next_id = stage
            @next_slot = slot
          end

          def verify_next_assignment(**)
            manager = next_manager
            @owner.reject!(reason: :next_binding_unavailable) unless manager
            projection = manager.next_assignment(task_id: @task_context[:task_id], function_id: @next_operation.dig(:destination, :function_id))
            @owner.reject!(reason: projection[:reason] || :next_binding_unavailable) unless projection[:success] == true
            unless projection[:task_id] == @task_context[:task_id] && projection.dig(:relationship,
                                                                                     :action_id) == @next_operation.dig(:destination, :function_id)
              @owner.reject!(reason: :chain_binding_mismatch)
            end
          end

          def commit_next(acknowledgement:, **)
            prepare_next
            return unless @next_operation

            receipt = @prior[:receipt]
            assignment = @next_operation.except(:input_ref, :materials).merge(
              schema: 1, project_ref: @assignment[:project_ref], request_ref: @assignment[:request_ref], request_revision: @assignment[:request_revision],
              request_digest: @assignment[:request_digest], scope_ref: @arguments[:scope_ref], operation_id: @next_id, output_scope: @arguments[:scope_ref],
              predecessor_effect_ref: receipt[:reference], predecessor_effect_digest: receipt[:digest],
              measurement_ref: acknowledgement[:reference], measurement_digest: acknowledgement[:digest]
            )
            assignment[:construction_policy] = @request[:construction_policy] if @request[:request_kind] == 'construct'
            bytes = Legion::Extensions::Developer::Helpers::ProjectSchema.bytes(value: assignment)
            committed = @owner.commit_material(scope_ref: @arguments[:scope_ref], operation_id: @arguments[:operation_id], role: 'assignment',
                                               bytes: bytes, expected_absence: @next_slot[:expected_absence], task_context: @task_context)
            @owner.reject!(reason: committed[:reason]) unless committed[:success]
            unless committed[:reference] == @next_slot[:reference] && committed[:digest] == Digest::SHA256.hexdigest(bytes)
              @owner.reject!(reason: :digest_mismatch)
            end
            { scope_ref: @arguments[:scope_ref], operation_id: @next_id, input_ref: committed[:reference], input_digest: committed[:digest] }
          end

          def next_manager(**)
            specification = Gem.loaded_specs['lex-tasker'] || Gem::Specification.find_all_by_name('lex-tasker',
                                                                                                  ">= #{MINIMUM_TASKER_VERSION}").max_by(&:version)
            return unless specification && specification.version >= Gem::Version.new(MINIMUM_TASKER_VERSION)

            require 'legion/extensions/tasker/runners/task_manager'
            manager = Legion::Extensions::Tasker::Runners::TaskManager
            manager if manager.respond_to?(:next_assignment)
          rescue LoadError => e
            handle_exception(e, level: :warn, operation: :validator_next_assignment)
            nil
          end

          def declined(reason:, **)
            log.warn "[validator] action=project_measurement_declined reason=#{reason}"
            result = @arguments.merge(success: false, status: 'task.failed', outcome: 'declined', reason: reason)
            if @prior&.dig(:state) == :completed && @acknowledgement && @measurement
              result = result.merge(measurement_ref: @acknowledgement[:reference], measurement_digest: @acknowledgement[:digest],
                                    measurement_outcome: @measurement[:status], effect: @prior[:receipt])
            end
            result
          end
        end
      end
    end
  end
end
