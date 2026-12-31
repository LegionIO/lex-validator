# lex-validator

Fleet pipeline validation for LegionIO. Validator receives implemented work items, measures tests and lint through Exec, runs requested security and adversarial review checks, and records the approval or structured feedback used by the next installed relationship.

```text
lex-assessor → lex-planner → lex-developer → lex-validator → ship
                                                ↓
                                      rejected → lex-developer
```

Validation uses measured evidence at that existing stage. The installed relationships own onward delivery and the release owner decides whether to ship. RSpec and RuboCop must both pass. Optional checks can block approval. A missing report, disabled check or unverified PR cannot establish approval.

## Installation

```ruby
gem 'lex-validator'
```

## Configure a local project

Load `lex-exec` 0.1.11 or later in the host and configure the receiver's canonical project directory under `extensions.validator.projects`.

```json
{
  "extensions": {
    "validator": {
      "projects": { "example/ruby": "/srv/reviewed/ruby" },
      "quality_gate_threshold": 0.8,
      "quality_weights": {
        "completeness": 0.35,
        "correctness": 0.35,
        "quality": 0.20,
        "security": 0.10
      }
    }
  }
}
```

Defaults live in `Legion::Extensions::Validator.default_settings`. At initialization, existing `fleet.validation.quality_gate_threshold`, `fleet.validation.quality_weights` and `fleet.llm.validator_timeout_seconds` values populate the corresponding extension defaults. Explicit `extensions.validator` values take precedence. Load configuration before the extension; later changes to the legacy namespace do not replace already initialized native settings.

The project key is `owner/name` when the work item includes an owner, or just `name` otherwise. A work item cannot supply the checkout path, a shell command, a score or a test report. The default project list is empty. The existing Validator subscription receives Fleet work items through the normal job engine. Local callers remain supported. The host owns HTTP/MCP exposure and honors normal configured opt-outs; this extension adds no blanket exposure override.

Use only projects whose source, dependencies, Gemfile and test configuration you trust. Tests and RuboCop can execute project Ruby. Keep generated proposals outside these directories until reviewed. Exec runs the full suite and, if it succeeds, full lint against the existing frozen bundle. Exec creates fresh reports under the project's `tmp/` directory and installs no dependencies.

## Validate a work item

```ruby
require 'legion/extensions/exec'
require 'legion/extensions/validator'

result = Legion::Extensions::Validator::Runners::Validator.validate(
  work_item: {
    work_item_id: 'example-1',
    repo: { owner: 'example', name: 'ruby' },
    config: { validation: { enabled: true, run_tests: true, run_lint: true } },
    pipeline: { stage: 'implemented', trace: [], attempt: 0, feedback_history: [] }
  }
)
review = result.dig(:work_item, :pipeline, :review_result)
approved = review[:success] && review[:status] == :passed && review[:verdict] == 'approved'
```

The outer `success` indicates that the runner produced a decision. Only the nested review establishes approval. The runner preserves the existing trace and accepts a direct `work_item:`, relationship `results:` as a Hash or JSON string, or `args:` containing a work item.

Approved work enters `shipping`. A measured rejection stays at `validated` and appends one round to `pipeline.feedback_history`. Both decisions finish the validation task so a configured relationship can inspect the review. A completed task alone cannot distinguish them.

When evidence is missing, `validate` returns `status: 'task.skipped'` alongside the work item. The nested review stays `:unassessed`, the pipeline stays at `validated` and no feedback round is added. The job engine skips relationship checks and Synapse receives no success credit or penalty.

| Review status | Meaning |
|---|---|
| `:passed` | All requested checks passed and the weighted score met the threshold. |
| `:failed` | A measured check failed, a reviewer dissented or the score fell below the threshold. |
| `:unassessed` | Required evidence is unavailable. The aggregate is `nil` and the verdict is rejected. |

`review[:checks]` contains per-check status, exit codes and parsed counts. `review[:measured_dimensions]` names the observed scores. The gate normalizes weights over measured dimensions. A failed check blocks approval even when its weight is small.

An exact tie meets the threshold. Validator normally reports three decimals. It preserves extra precision if rounding would change the decision. For example, 121 passing and 81 pending examples with clean lint, no optional checks and the default weights score about 0.799505. The review fails at 0.8.

`passing?` compares the supplied aggregate and never recalculates a saved result with later weights. When calculating a new score for an additional cutoff, supply that cutoff to both calls. The gate retains any extra digits needed for either cutoff. This does not change the threshold used for project approval.

```ruby
gate = Legion::Extensions::Validator::Helpers::QualityGate
score = gate.score(completeness: 2.fdiv(3), correctness: 1.0, quality: nil, security: nil, threshold: 0.8332)
gate.passing?(score: score, threshold: 0.8332) # true
```

An interrupted report or an approval with outstanding issues cannot establish a pass. A confirmed failed check still supplies feedback when another check could not run.

| Dimension | Evidence |
|---|---|
| Completeness | Passing examples divided by all examples. Pending examples earn no credit. Empty and all-pending suites are unassessed. |
| Correctness | RuboCop inspected at least one file, reported no offenses and exited successfully. |
| Quality | All requested reviewers approved a real, complete diff. |
| Security | The requested Eval scan inspected files with no findings. |

Optional reviews use the native `Legion::LLM::Helper#llm_structured` operation (Legion LLM 0.16.9 or later). The shared LLM owner retains routing, schema handling and retries. A valid structured result still requires every reviewer to return a consistent approval.

Set `security_scan: true` to use the optional `lex-eval` security evaluator on `pipeline.changes`. Set `adversarial_review: true` to use the configured Legion LLM with the local Git diff against HEAD for those files. Review sends that diff to the configured model. The default limits are 100 Ruby, Rake or gemspec files, 1 MiB per file, five reviewers and 120 seconds per review round. Set the reviewer count in `config.implementation.validators`. Blank or truncated diffs and unavailable reviewers block approval.

Skipping validation, tests or lint leaves the item unassessed. A work item with `pipeline.pr_number` also stays unassessed because local verification cannot establish the current remote head or resolution of external review threads. A passing local result only describes the actual checkout at verification time.

## Reuse an existing verification

Trusted in-process callers can pass the direct result of Exec to the helper. Never accept this evidence from a model or remote request.

```ruby
require 'legion/extensions/validator/helpers/quality_gate'

verification = Legion::Extensions::Exec::Runners::Bundler.verify_project(path: reviewed_path)
review = Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: verification)
```

## Transport

The existing `Actor::Validator` subscription selects `Runners::Validator.validate` on the `lex.validator` exchange and `lex.validator.runners.validator` queue, using `lex.validator.runners.validator.#`. Framework actor defaults own acknowledgments, task generation and relationship checks. Native settings can disable or restrict this receiver.

## Development

```sh
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

MIT
