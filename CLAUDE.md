# lex-validator: Fleet Pipeline Validation

**Level 3 Documentation**
- **Parent**: `CLAUDE.md` (monorepo root)

## Purpose

Fourth and final stage of the Fleet Pipeline. Receives implemented work items, runs tests (rspec), lint (rubocop), security scan, and adversarial multi-model LLM review. Applies a quality gate with weighted scoring and renders a verdict (approved/rejected). Approved items route to the ship runner. Rejected items route back to the developer for feedback incorporation.

**Gem**: `lex-validator`
**Version**: 0.1.0
**Namespace**: `Legion::Extensions::Validator`

## Key Design Decisions

- **Unanimity gate**: All k validators must approve. Any dissent = rejection. Fail closed on LLM errors.
- **Own implementation**: `ReviewOrchestrator` is NOT inherited from lex-eval `AgenticReview`. Uses `Legion::LLM::Prompt.dispatch` with post-hoc JSON extraction to preserve pipeline tracing.
- **Quality gate scoring** (absorbed from lex-factory): Completeness 35%, Correctness 35%, Quality 20%, Security 10%. Pass threshold >= 0.8.
- **Intent variation**: Each reviewer gets a different `intent.capability` to encourage Router model diversity (MAKER paper).

## Runners

### `Runners::Validator`
- `validate(work_item:, **)` -- Run tests, lint, security scan, adversarial review, quality gate, render verdict

## Helpers

- `Helpers::QualityGate` -- Weighted scoring with configurable threshold (absorbed from lex-factory)
- `Helpers::TestRunner` -- Delegates to lex-exec for rspec, rubocop, security scan
- `Helpers::ReviewOrchestrator` -- k-factor adversarial review with unanimity gate, varied intent per reviewer

## Transport

- Exchange: `lex.validator` (topic, durable)
- Queue: `lex.validator.runners.validator` (durable, routing key `lex.validator.runners.validator.#`)

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```
