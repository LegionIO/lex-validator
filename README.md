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

Configure the receiver's canonical trusted project directory under `extensions.validator.projects`. Ordinary local verification remains supported with Exec 0.1.11 or later. Native bound reports require Exec 0.1.25 or later; the Fleet candidate path additionally requires the compatible `CheckoutIdentity` contract (Exec 0.1.26). PR work uses the optional native `Github::Client#pull_request_evidence` contract when available (GitHub 0.3.19). Availability of these APIs is separate from package publication or deployment.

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
# The existing Developer result carries the project-supplied check context
# and the actual immutable candidate produced by successful native writes.
result = Legion::Extensions::Validator::Runners::Validator.validate(results: developer_result)
review = result.dig(:work_item, :pipeline, :review_result)
review[:status] # :passed, :failed, or :unassessed
```

The work item carries the existing native Exec binding at `verification_binding`: `project_ref`, `scope_ref`, `operation_id`, `implementation_ref`, `manifest`, `source_set_digest`, `check_contract_ref`, `check_contract_digest`, and `check_contract`. The project independently supplies the baseline source declaration and mandatory check contract. Developer preserves that context and emits its actual committed candidate. Existing `base_ref` retains the verified full immutable baseline commit across retries.

Validator checks the configured native checkout, full candidate/base commits and lineage, exact declared source bytes, native report digest and terminal check executions. It checks the candidate again after optional review and PR reads. A branch name, path, success flag or PR number cannot substitute for this evidence. Missing, changed, unsupported or mismatched evidence is unassessed; it is never manufactured from the selected checkout.

The candidate path requires the native checkout observation to remain clean. A project that tracks mutable test outputs, such as an RSpec status file rewritten by the suite, can remain unassessed even when its declared source bytes match. Validator does not discard work or invent an ignore list for those changes. Ordinary trusted local verification and scalar quality measurement remain available; the project owner must establish a suitable candidate/check-output boundary before claiming candidate validation.

The outer `success` indicates that the runner produced a decision. Only the nested review establishes approval. The runner preserves the existing trace and accepts a direct `work_item:`, relationship `results:` as a Hash or JSON string, or `args:` containing a work item.

Approved work enters `shipping`. A measured rejection stays at `validated` and appends one round to `pipeline.feedback_history`. Both decisions finish the validation task so a configured relationship can inspect the review. A completed task alone cannot distinguish them. The verdict is a validation result; the next owner retains its existing actions and native controls. Validator never merges, publishes or grants release authority.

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

For bound candidates the requested review uses the actual native diff from immutable `base_ref` to `verification_binding.implementation_ref`; an empty or unverifiable diff supplies no approval.

Set `security_scan: true` to use the optional `lex-eval` security evaluator on `pipeline.changes`. Set `adversarial_review: true` to use the configured Legion LLM with the verified baseline-to-candidate Git diff for those files. Review sends that diff to the configured model. The default limits are 100 Ruby, Rake or gemspec files, 1 MiB per file, five reviewers and 120 seconds per review round. Set the reviewer count in `config.implementation.validators`. Blank or truncated diffs and unavailable reviewers block approval.

Skipping validation, tests or lint leaves the item unassessed. PR-bearing candidates still receive their supported safe project measurement. This existing pipeline uses only its native default-public GitHub client. Before any PR request, the declared source must match public GitHub on supported HTTPS443 or gitSSH22 and independently match an actual registered checkout destination. Missing source, custom host, mismatched destination or unselected provider stays unassessed after safe project measurement. Incoming endpoints/tokens never select or redirect the client; the standalone native Enterprise client API is unchanged.

The existing PR guards require fresh native evidence for the exact candidate head and no unresolved review threads, including outdated unresolved threads. Missing or changed PR evidence withholds overall approval while `project_measurement` retains the actual measured status, checks and score. An observed local failure remains corrective feedback.

Other returned PR facts, such as draft state, review decision and reported CI contexts, do not create a universal merge policy. Validator does not invent approval counts, author/bot filters, default-branch rules or a global CI requirement inventory. Only the project's declared check requirements define its measurement. A successful validation is not merge authorization.

## Reuse an existing verification

Ordinary trusted in-process callers can still measure their own exact local Exec result without the Fleet candidate path or PR requirements. Scalar `score` and `passing?` calls keep their existing signatures. Never accept supplied result claims from a model or remote request as execution proof.

```ruby
require 'legion/extensions/validator/helpers/quality_gate'

verification = Legion::Extensions::Exec::Runners::Bundler.verify_project(path: reviewed_path)
review = Legion::Extensions::Validator::Helpers::QualityGate.measure(verification: verification)
```

## Measure a supplied project report

`Helpers::TestRunner.verify_report(verification:, expected:, **)` reads an already decoded immutable native Ruby report. It performs no project lookup, checkout observation or execution. Existing candidate validation shares its native schema, binding, digest and terminal-execution checks with this reader.

Supply independent expectations from the original project/check owner: `project_ref`, `scope_ref`, original verification `operation_id`, `implementation_ref`, `source_set_digest`, `check_contract_ref`, `check_contract_digest`, ordered `checks: ['rspec', 'rubocop']`, `report_digest` and `execution_refs`. The execution references are the original parent-generated `start_id` strings in check order; they must be nonempty and distinct. Never derive these expectations from the submitted report.

Also supply `expected[:material_bytes]` and `expected[:material_digest]` for the exact original report material. Its raw SHA-256 and decoded value must match independently; that byte commitment is separate from Exec's native `report_digest`. Do not reserialize a received object to manufacture the original bytes. Unbound reports retain their trusted local path. Python native-suite reports are unsupported.

A valid report retains Exec's shape and adds its exact `verified_binding` and `execution_refs`. `QualityGate.measure` carries that binding as `verification` with `claim: :project_verification`; its checks, score, precision, threshold and historical verdict strings are unchanged. A complete failed suite remains failed. Missing or interrupted evidence remains unassessed.

## Dormant Project receiver

`Runners::Project.measure(scope_ref:, operation_id:, input_ref:, input_digest:, **)` consumes a declared project assignment through optional native Developer custody. It requires the compatible `lex-developer >= 0.1.8` material/recovery contract only when invoked. Generic report translation, scalar measurement, local validation and review remain usable without Developer, GAIA, Growth or Synapse.

The immutable assignment declares `verification_ref`, `verification_digest` and `verification_expected`; the report uses material role `project_verification`. The receiver commits only its assigned `outputs[:project_measurement]` slot, using role `project_measurement`. Optional `security_ref`/`security_digest` and `review_ref`/`review_digest` supply complete existing reports under their corresponding roles; this path performs no scans or model calls.

With optional Developer `>= 0.1.15`, native task context selects its existing `LocalProjectRequest` owner for a LOCAL invocation. Developer retains owner isolation, material integrity and effect custody. LOCAL receipts bind scope and the actual task without a tenant or fleet root identity; missing owner or storage remains unavailable. A LOCAL measurement never falls back to fleet custody after refusal and never consults Tasker. A declared successor remains held as `next_binding_unavailable` with the completed measurement and receipt retained. Use a terminal measurement assignment for this local component path.

Declare verification on a new immutable request before producing its report. The producing owner commits Exec's exact report bytes under the declared `project_verification` slot and supplies the separate material digest, canonical report digest and ordered parent execution references in the measurement assignment. An earlier artifact-only request cannot gain proof by relabeling its candidate or result. This remains project verification; independent Eval, fleet delivery, deployment, reversal and RSI require their own actual evidence.

Actual acknowledged material publication is the effect. Native custody admits intent, records the returned material reference/digest/byte length, verifies the stored original bytes and completes the same receipt. Full scores stay in measurement JSON bytes; bounded effect evidence contains the actual material acknowledgment. Replay reopens that material and receipt without measuring or executing again. A declared successor requires the compatible native `TaskManager.next_assignment` read to verify the original installed edge and admitted graph against the declared next operation. Only then can the preassigned `assignment` material bind the completed effect receipt and be returned under `next`; Tasker still owns dispatch. Until that read is available and qualified, `next_binding_unavailable` retains the completed measurement reference/digest, `measurement_outcome` and effect receipt, without successor bytes or remeasurement. Terminal requests without a selected successor make no Tasker call or component lookup.

Project actor admission defaults to `extensions.validator.runners.project.enabled: false`. Its separate `remote_invocable: true` setting selects broker location when enabled; it is not an authorization decision. The literal subscription tunes prefetch to one and otherwise uses native lifecycle, routing, acknowledgments and retry. Standard generated transport supplies `lex.validator.runners.project.#` on `lex.validator`; no second queue path is introduced. Native HTTP/operator controls remain in place, and the new definition excludes MCP tool discovery.

Enable the native runner flag in host configuration before a normal boot only for a qualified deployment. That same explicitly configured flag selects the existing Data service requirement before extension-default merging. Missing managed custody holds Project alone. Source or package availability does not establish loaded deployment, broker delivery, restart or reversal; new project graphs remain inactive until their owners verify those separately.

## Transport

The existing `Actor::Validator` subscription selects `Runners::Validator.validate` on the `lex.validator` exchange and `lex.validator.runners.validator` queue, using `lex.validator.runners.validator.#`. Framework actor defaults own acknowledgments, task generation and relationship checks. Native settings can disable or restrict this receiver.

## Development

`Runners::Validator` exposes only `validate`. `Helpers::Validation` owns its orchestration; helper methods do not create additional runner operations. Diagnostics trace native measurement and evidence stages at debug, validation/review starts and completions at info, unavailable evidence at warn, and propagated programming faults at error. Model requests retain the framework agent-call log events; prompts and diffs are not added to diagnostics.

```sh
bundle install
mkdir -p tmp
bundle exec rspec --format json --out tmp/rspec_results.json --format progress --out tmp/rspec_progress.txt
bundle exec rubocop -A
```

The ordinary full suite runs against published Exec 0.1.25 and GitHub 0.3.8, uses released Host interfaces only for development framework tests, and verifies supported local callers plus explicit optional-contract absence. The separate native companion lane pins the real owner implementations and exercises actual fixture Git commits, source/report checks and PR JSON/HTTP handling. Verification child processes and HTTP are substituted; no customer project, live delivery or merge is exercised. Native custody fixtures use the real Data, Developer and Tasker owners with isolated SQLite: acknowledged material replay, original graph-bound successor input and changed-graph refusal retain their exact receipts without another measurement. This qualifies the native protocol and controlled material/identity cases, not every real project, execution isolation, publication or deployment.

MIT
