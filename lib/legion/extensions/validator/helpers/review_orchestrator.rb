# frozen_string_literal: true

require 'concurrent'
require 'legion/extensions/validator/helpers/checks'
require 'legion/extensions/validator'
require 'legion/json/helper'
require 'legion/llm'
require 'legion/llm/helper'

module Legion
  module Extensions
    module Validator
      module Helpers
        module ReviewOrchestrator
          extend Legion::LLM::Helper
          extend Legion::JSON::Helper
          extend Legion::Logging::Helper
          extend Legion::Settings::Helper
          extend self

          REVIEW_PROMPT_TEMPLATE = <<~PROMPT
            You are a senior code reviewer performing an adversarial review of a code change.
            Your job is to find bugs, security issues, logic errors, and quality problems.

            Be thorough and critical. If you see ANY issue, reject the change.

            ## Work Item
            Title: %<title>s
            Repository: %<repo>s
            Language: %<language>s

            ## Diff
            %<diff>s

            ## Instructions
            Respond with a JSON object inside a fenced code block:
            ```json
            {
              "verdict": "approve" or "reject",
              "confidence": 0.0 to 1.0,
              "issues": ["list of specific issues found"],
              "summary": "brief explanation of your verdict"
            }
            ```
          PROMPT

          REVIEW_SCHEMA = {
            type:       :object,
            properties: {
              verdict:    { type: :string, enum: %w[approve reject] },
              confidence: { type: :number, minimum: 0.0, maximum: 1.0 },
              issues:     { type: :array, items: { type: :string } },
              summary:    { type: :string }
            },
            required:   %i[verdict confidence issues summary]
          }.freeze

          CAPABILITY_LEVELS = %i[basic moderate reasoning].freeze

          def review(work_item:, diff:, k:, **)
            return unassessed(:invalid_reviewer_count) unless k.is_a?(Integer) && k.between?(1, settings[:max_reviewers])
            return unassessed(:missing_diff) unless diff.is_a?(String) && !diff.strip.empty?

            exclude = build_upstream_exclusion(work_item: work_item)
            timeout = settings[:validator_timeout_seconds]

            log.info "[validator] action=review_start reviewers=#{k} timeout_seconds=#{timeout}"
            futures = (0...k).map do |i|
              Concurrent::Future.execute do
                run_single_review(work_item: work_item, diff: diff, index: i, exclude: exclude)
              end
            end

            reviews = collect_reviews(futures: futures, timeout: timeout)
            approved = reviews.all? { |r| r[:verdict] == 'approve' }
            status = approved ? :passed : :failed
            status = :unassessed if reviews.any? { |r| r[:error] }
            merged_feedback = extract_merged_feedback(reviews: reviews)
            log.info "[validator] action=review_complete status=#{status} reviewers=#{reviews.size} issues=#{merged_feedback.size}"

            { success: approved, status: status, verdict: approved ? 'approved' : 'rejected', reviews: reviews, merged_feedback: merged_feedback }
          end

          def parse_review_response(content:, **)
            return invalid_review unless content.is_a?(String)

            parsed = json_load(extract_json(content))
            return invalid_review unless Legion::Extensions::Validator::Helpers::Checks.valid_review?(parsed: parsed)

            parsed.slice(:verdict, :confidence, :issues, :summary)
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :parse_review_response)
            invalid_review
          end

          def intent_for_reviewer(index:, base_difficulty:, **)
            base_idx = difficulty_to_capability_index(base_difficulty)
            shifted = (base_idx + index) % CAPABILITY_LEVELS.size
            { capability: CAPABILITY_LEVELS[shifted] }
          end

          def unassessed(reason)
            log.warn "[validator] action=review_unassessed reason=#{reason}"
            { success: false, status: :unassessed, error: reason, verdict: 'rejected', reviews: [], merged_feedback: [] }
          end

          def invalid_review
            log.warn '[validator] action=review_invalid'
            { verdict: 'reject', confidence: 0.0, error: :invalid_review,
              issues: ['Failed to parse review response'], summary: 'Review response was invalid' }
          end

          def collect_reviews(futures:, timeout:, **)
            deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout
            futures.each_with_index.map do |future, i|
              result = future.value([deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC), 0].max)
              next result unless result.nil?

              if future.rejected?
                case future.reason
                when NameError, TypeError, ArgumentError, FrozenError, NotImplementedError
                  handle_exception(future.reason, level: :error, handled: false, operation: :validator_review, reviewer: i)
                  raise future.reason
                end

                handle_exception(future.reason, level: :warn, operation: :validator_review, reviewer: i)
                { verdict: 'reject', confidence: 0.0, error: :review_unavailable,
                  issues: ["Reviewer #{i} unavailable"],
                  summary: 'Validator exception — fail closed' }
              else
                timeout_review(index: i, timeout: timeout)
              end
            end
          end

          def timeout_review(index:, timeout:, **)
            log.warn "[validator] action=review_timeout reviewer=#{index} timeout_seconds=#{timeout}"
            { verdict: 'reject', confidence: 0.0, error: :timeout,
              issues: ["Reviewer #{index} timed out after #{timeout}s"],
              summary: 'Validator timeout — fail closed' }
          end

          def extract_merged_feedback(reviews:, **)
            reviews
              .flat_map { |r| Array(r[:issues]) }
              .reject(&:empty?)
              .uniq
          end

          def run_single_review(work_item:, diff:, index:, exclude: {}, **)
            difficulty = work_item.dig(:config, :estimated_difficulty) || 0.5
            intent = intent_for_reviewer(index: index, base_difficulty: difficulty)
            prompt = build_review_prompt(work_item: work_item, diff: diff)

            log.unknown "[validator] action=agent_call_start operation=adversarial_review reviewer=#{index}"
            response = llm_structured(
              messages: [{ role: 'user', content: prompt }],
              schema:   REVIEW_SCHEMA,
              tools:    [],
              exclude:  exclude,
              intent:   intent,
              caller:   { extension: 'lex-validator', operation: "adversarial_review_#{index}" },
              agent:    {
                id:   "fleet:validator:reviewer_#{index}",
                name: "Fleet Validator Reviewer #{index}",
                type: :autonomous,
                goal: "Review: #{work_item[:title]}"
              },
              tracing:  {
                trace_id:       work_item[:work_item_id],
                correlation_id: work_item[:source_ref]
              }
            )

            log.unknown "[validator] action=agent_call_complete operation=adversarial_review reviewer=#{index} valid=#{response[:valid] == true}"
            return invalid_review unless response[:valid] == true && response[:error].nil? &&
                                         !Legion::Extensions::Validator::Helpers::Checks.interrupted?(report: response)

            parsed = response[:data]
            return invalid_review unless Legion::Extensions::Validator::Helpers::Checks.valid_review?(parsed: parsed)

            parsed.slice(:verdict, :confidence, :issues, :summary)
          end

          def build_review_prompt(work_item:, diff:, **)
            format(
              REVIEW_PROMPT_TEMPLATE,
              title:    work_item[:title],
              repo:     "#{work_item.dig(:repo, :owner)}/#{work_item.dig(:repo, :name)}",
              language: work_item.dig(:repo, :language) || 'unknown',
              diff:     diff
            )
          end

          def build_upstream_exclusion(work_item:, **)
            exclude = {}
            Array(work_item.dig(:pipeline, :trace)).each do |t|
              next unless t[:model]

              (exclude[t[:provider]&.to_sym] ||= []) << t[:model]
            end
            exclude.each_value(&:uniq!)
            exclude
          end

          def extract_json(content)
            match = content.match(/```(?:json)?\s*\n?(.*?)\n?```/m)
            return match[1].strip if match

            content.strip
          end

          def difficulty_to_capability_index(difficulty)
            case difficulty
            when 0.0...0.3 then 0 # :basic
            when 0.3...0.6 then 1 # :moderate
            else 2                # :reasoning
            end
          end
        end
      end
    end
  end
end
