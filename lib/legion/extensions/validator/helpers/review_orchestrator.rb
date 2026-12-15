# frozen_string_literal: true

require 'json'
require 'concurrent'

module Legion
  module Extensions
    module Validator
      module Helpers
        module ReviewOrchestrator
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

          def review(work_item:, diff:, k:)
            return { verdict: 'approved', reviews: [], merged_feedback: [] } if k.zero?

            exclude = build_upstream_exclusion(work_item: work_item)
            timeout = Legion::Settings.dig(:fleet, :llm, :validator_timeout_seconds) || 120

            futures = (0...k).map do |i|
              Concurrent::Future.execute do
                run_single_review(work_item: work_item, diff: diff, index: i, exclude: exclude)
              end
            end

            reviews = collect_reviews(futures: futures, timeout: timeout)
            verdict = reviews.all? { |r| r[:verdict] == 'approve' } ? 'approved' : 'rejected'
            merged_feedback = extract_merged_feedback(reviews: reviews)

            { verdict: verdict, reviews: reviews, merged_feedback: merged_feedback }
          end

          def parse_review_response(content:)
            json_str = extract_json(content)
            parsed = ::JSON.parse(json_str, symbolize_names: true)
            validate_review(parsed)
          rescue ::JSON::ParserError, TypeError => e
            { verdict: 'reject', confidence: 0.0,
              issues: ["Failed to parse review response: #{e.message}"],
              summary: 'Review response was not valid JSON' }
          end

          def intent_for_reviewer(index:, base_difficulty:)
            base_idx = difficulty_to_capability_index(base_difficulty)
            shifted = (base_idx + index) % CAPABILITY_LEVELS.size
            { capability: CAPABILITY_LEVELS[shifted] }
          end

          private

          def collect_reviews(futures:, timeout:)
            futures.each_with_index.map do |future, i|
              result = future.value(timeout)
              next result unless result.nil?

              if future.rejected?
                { verdict: 'reject', confidence: 0.0,
                  issues: ["Reviewer #{i} raised an unhandled exception: #{future.reason&.message}"],
                  summary: 'Validator exception — fail closed' }
              else
                timeout_review(index: i, timeout: timeout)
              end
            end
          end

          def timeout_review(index:, timeout:)
            { verdict: 'reject', confidence: 0.0,
              issues: ["Reviewer #{index} timed out after #{timeout}s"],
              summary: 'Validator timeout — fail closed' }
          end

          def extract_merged_feedback(reviews:)
            reviews
              .flat_map { |r| Array(r[:issues]) }
              .reject(&:empty?)
              .uniq
          end

          def run_single_review(work_item:, diff:, index:, exclude: {})
            difficulty = work_item.dig(:config, :estimated_difficulty) || 0.5
            intent = intent_for_reviewer(index: index, base_difficulty: difficulty)
            prompt = build_review_prompt(work_item: work_item, diff: diff)

            response = Legion::LLM::Prompt.dispatch(
              prompt,
              schema:  REVIEW_SCHEMA,
              tools:   [],
              exclude: exclude,
              intent:  intent,
              caller:  { extension: 'lex-validator', operation: "adversarial_review_#{index}" },
              agent:   {
                id:   "fleet:validator:reviewer_#{index}",
                name: "Fleet Validator Reviewer #{index}",
                type: :autonomous,
                goal: "Review: #{work_item[:title]}"
              },
              tracing: {
                trace_id:       work_item[:work_item_id],
                correlation_id: work_item[:source_ref]
              }
            )

            content = response.respond_to?(:message) ? response.message[:content] : response[:content]
            parse_review_response(content: content)
          rescue StandardError => e
            { verdict: 'reject', confidence: 0.0,
              issues: ["Reviewer #{index} failed: #{e.message}"],
              summary: "LLM review error: #{e.message}" }
          end

          def build_review_prompt(work_item:, diff:)
            format(
              REVIEW_PROMPT_TEMPLATE,
              title:    work_item[:title],
              repo:     "#{work_item.dig(:repo, :owner)}/#{work_item.dig(:repo, :name)}",
              language: work_item.dig(:repo, :language) || 'unknown',
              diff:     diff
            )
          end

          def build_upstream_exclusion(work_item:)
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

          def validate_review(parsed)
            parsed[:verdict] = parsed[:verdict]&.downcase || 'reject'
            parsed[:confidence] = (parsed[:confidence] || 0.0).to_f.clamp(0.0, 1.0)
            parsed[:issues] = Array(parsed[:issues])
            parsed[:summary] = parsed[:summary] || ''
            parsed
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
