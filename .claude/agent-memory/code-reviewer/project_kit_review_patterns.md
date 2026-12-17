---
name: kit-review-patterns
description: Recurring findings and reviewer-tool quirks when reviewing AI Governance Kit upgrades/changes in this pwa repo (hooks, guard, recorders, project-owned gates)
metadata:
  type: project
---

Recurring things to check on any Kit (governance) change here, first seen in the 2.36.14 upgrade review (2026-12-17):

- Project-owned gates are NOT covered by the Kit guard's GATE_PATHS or by check-ratchets.sh: scripts/check-after-edit.sh,
  scripts/check-html-js.mjs, scripts/check-coverage.mjs (holds the real 80% coverage floor), scripts/test-check-after-edit.sh.
  The guard has no extension file. Re-check whether this gap is still open.
- Defect logging is double-sourced: record-review.sh / record-pr-review.sh auto-log the reviewer's `DEFECT:` lines through
  scripts/log-defect.sh, but CLAUDE.md (Defect density policy) and the project checklist in code-reviewer.md still tell the
  author to run log-defect.sh, which produces duplicate .claude/defects.jsonl entries (review-source only, so not the release gate).
- .husky/pre-commit keeps the project's own marker-hash check at the top AND calls verify-review-proof.sh + ci-local.sh at the
  end. Both hash plain `git diff --cached`, so they agree. Confirm that still holds if either side changes.
- The PreToolUse require-push-approval.sh gates EVERY push (it ignores .claude/protected-branches), while CLAUDE.md says
  feature branches push freely. This predates the upgrade.

**Why:** these are what needed real verification, not just reading the diff.
**How to apply:** grep these first on governance diffs; mark any behavior you could not run as unverified (no shell).

Reviewer-tool quirk: the guard refuses a Grep `glob` with a brace group that contains `/` (e.g. `{CLAUDE.md,.claude/x.md}`).
Use one Grep call per path instead.
