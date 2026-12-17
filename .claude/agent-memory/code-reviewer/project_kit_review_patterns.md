---
name: kit-review-patterns
description: Recurring findings and reviewer-tool quirks when reviewing AI Governance Kit upgrades/changes in this pwa repo (hooks, guard, recorders, project-owned gates)
metadata:
  type: project
---

Recurring things to check on any Kit (governance) change here, first seen in the 2.36.14 upgrade review (2026-12-17):

- Project-owned gates are NOT covered by the Kit guard's GATE_PATHS or by check-ratchets.sh: scripts/check-after-edit.sh,
  scripts/check-html-js.mjs, scripts/check-coverage.mjs (holds the real 80% coverage floor), scripts/test-check-after-edit.sh.
  Logged in defects.jsonl 2026-12-17 and left open on purpose: do not re-raise unless it changes.
- Defect logging is double-sourced (recorders auto-log DEFECT: lines AND CLAUDE.md tells the author to run log-defect.sh).
  Logged 2026-12-17 and left open on purpose: do not re-raise.
- CI workflow is disabled by user decision (CI runs locally via ci-local.sh): never flag "CI not running".
- .husky/pre-commit keeps the project's own marker-hash check at the top AND calls verify-review-proof.sh + ci-local.sh at the
  end. Both hash plain `git diff --cached`, so they agree. Confirm that still holds if either side changes.
- Push-gate scope: PreToolUse require-push-approval.sh gates EVERY push (ignores .claude/protected-branches); .husky/pre-push
  and CLAUDE.md say feature branches push freely. Fails closed (over-blocks). Predates 2.36.14.
- settings.json hook wrappers: five PreToolUse gates got the `[ -x "$CLAUDE_PROJECT_DIR/..." ] || exit 2` fail-closed guard,
  but require-release-density.sh and require-trend-audit.sh did not (plain `cd ... && ./script`, exit 1/127 = non-blocking).
  Release gate is dormant today. Check whether a later change fixed it.
- scripts/track-merge-for-audit.sh is the OLD standalone-hook version; 2.36.14's require-merge-approval.sh calls it with
  "$PR" "$APPROVED_SHA" + KIT_AUDIT_STATE_DIR, which it ignores (re-parses PR = first number in the command). Sampling only.
- .gitignore lacks .claude/.recorder.log.1 (the recorders rotate the log at 256 KB).
- check-focused-tests.sh counts everything under e2e/ as a test file; e2e/fixtures.js and e2e/support/mock-controller.js
  have no test()/it( calls, so they do not trip the "no assertion" rule. Re-check if helpers gain test.extend-style calls.

- .claude/ci-checks.d/50-pr-size.sh (added 2026-12-17, project-owned): exempts files matching .claude/.kit-installed-hashes
  read from the INDEX (same branch can add its own exemptions; guard only asks on agent Edit/Write of that file), skips when
  origin/main is missing (fail-open), measures HEAD+index not the pushed ref in pre-push, ignores binaries. Re-check if changed.
  2nd review same day: script unchanged, those Warnings still open; also no committed self-test (like test-check-after-edit.sh),
  LIMIT not covered by check-ratchets.sh. Guard GATE_PATHS (guard-review-marker.sh:177) does match "ci-checks" and "installed".
- PR #21 merge-gate review (2026-12-17, head d95f236): PASS, no new Critical/Warning. Still-true Suggestions: push-scope mismatch
  (above), .recorder.log.1 not ignored, .kit-installed-hashes omits Kit-installed lane agents + ci-checks.d/README.md (pr-size
  counts them: stricter, not looser), release-density/trend-audit hooks unwrapped (logged 2026-12-17 13:07). Lane mode is OFF
  (.claude/review-lanes absent). record-review OTHER_RE expects .canary-scratch-<8 hex> but setup-canary.sh uses <id> (lane mode only).
- CLAUDE.md still describes test.yml as running server-side (lines ~30, 113, 142, 147, 154, 364) while the 2026-12-17 note says
  it is disabled; test.yml in the repo still has push/pull_request triggers (disabling is a GitHub-side setting, unverifiable here).

- scripts/ci-report.sh (staged 2026-12-17): posts the required `test` status from a local fresh clone. Reviewed FAIL: its
  skip grep `\btest\.(skip|fixme)\(` misses test.describe.skip/fixme and testInfo.skip; playwright.config.js has no forbidOnly
  (only the 80% coverage floor backstops .only); --dry-run only honoured as $1; runs test.yml's step list, not ci-local.sh's
  (no focused-tests/secret-files/file-size/kit-advisory); thresholds come from the tested commit. Re-check these on its next diff.
  Round 2 (same day): PASS. Fixed: jq on Playwright JSON .stats (expected>0, skipped/unexpected/flaky==0), --forbid-only, any-position
  --dry-run, calls ci-local.sh --no-tests. Open Warnings: in a clean clone check-ratchets.sh (index vs HEAD) and check-file-size.sh
  (staged, else KIT_BASE_REF, else "nothing to check" exit 0) are VACUOUS -> set KIT_BASE_REF=origin/main; --no-tests also skips any
  future *.slow.sh; coverage-raw/ not wiped before tests (a force-added coverage-raw/*.json would be merged); no self-test.
  General lesson: any Kit check that diffs index-vs-HEAD passes vacuously when run on a checked-out commit.
  Round 3 (same day): PASS. env KIT_BASE_REF=origin/main fixes check-file-size.sh only; check-ratchets.sh has NO KIT_BASE_REF
  support (index vs HEAD, lines 31-34/144/186), so ratchets stay vacuous and the new comment (ci-report.sh:80) claims otherwise.
  rm -rf coverage-raw before run_tests is correct (fixtures.js and check-coverage.mjs both use cwd/coverage-raw).
  Suggested fix: `git reset --soft $(git merge-base origin/main HEAD)` around ci-local so index-vs-HEAD checks see the branch.
  Whole-tree checks (secret-files, focused-tests via ls-files) are not in this class.
  Round 4 (same day): PASS. local_checks() soft-resets the CLONE to merge-base, runs ci-local, resets back to $sha. Verified by
  reading: reset only touches the private mktemp clone; restore failure returns 1 (step FAILs, failure posted for $sha); 50-pr-size
  merge-base(origin/main, base)=base, same count; check-file-size takes staged mode; ratchet waivers count across whole branch.
  Leftovers (Suggestions): sha==merge-base (ci-report on a main commit) is still vacuous; ci-report.sh still has no self-test.
- PR #21 merge-gate re-review (2026-12-17, head 562c053, 7003-line diff): PASS, no new Critical/Warning. Delta since d95f236 =
  ci-report.sh (as in round 4) + CLAUDE.md "CI runs locally" paragraph. Still-true: release-density/trend-audit hooks unwrapped,
  .recorder.log.1 not ignored, `gitleaks git` subcommand needs gitleaks >= 8.19 (unverified locally). security-sensitive.txt was empty.
- ci-report.sh audit() (staged 2026-12-17, branch agent/update-dev-deps): PASS. Fail-closed on every path read (npm/jq missing,
  error JSON, non-JSON, npm v6 format -> to_entries on null errors -> return 1). macOS retry = NODE_EXTRA_CA_CERTS from
  System.keychain (adds anchors, ignores keychain "Never Trust" settings; temp pem in $work, rm'd by trap). Open: CLAUDE.md
  "Dependency scanning" (~l.147) still says moderate/low are "visible" in CI (they are never printed); stderr discarded so the
  can't-run message hides the cause; typed-rest-client pins qs 6.15.1 nested (not bumped). Lockfile bumps all within ranges.
  Follow-up (same day): CLAUDE.md "Dependency scanning" rewritten; verified against ci-report.sh:89-116, now accurate (RESOLVED).
  Still stale: .github/workflows/test.yml:78 uses --audit-level=high (disabled workflow; moderate would print there, not here).
- PR #22 merge-gate (2026-12-17, head d6a48c6, 210 lines): PASS. Same audit() as staged review; lockfile = 7 version/resolved/
  integrity triples only, all dev:true, all dependents' ranges satisfied, qs deps (es-define-property, side-channel) present.
- .claude/harness.conf (staged 2026-12-17, branch agent/harness-setup): PASS w/ Warnings. Keys gate:/stack:/prepare: and values
  kit:/image:/npm-ci have NO schema in this repo (harness lives outside; guard blocks reading outside pwa/) -> unverifiable.
  Image kit-harness-web:local has no Dockerfile in repo; Playwright needs the exact Chromium build for lockfile @playwright/test
  (1.62.1 then), so any lockfile bump breaks the gate until the image is rebuilt. Gate `npx playwright test` lacks ci-report's
  --forbid-only, skipped==0 check and coverage floor (playwright.config.js has no forbidOnly). Offline OK by reading: index.html
  has no external resources, LAN IP routed by mock-controller.js page.route. coverage-raw/test-results ignored; .DS_Store not.

**Why:** these are what needed real verification, not just reading the diff.
**How to apply:** grep these first on governance diffs; mark any behavior you could not run as unverified (no shell).

Reviewer-tool quirks:
- The guard refuses a Grep `glob` with a brace group that contains `/` (e.g. `{CLAUDE.md,.claude/x.md}`). Use one Grep call per path.
- A ~6.8k-line PR diff exceeds one Read; read it in 300-600 line chunks (the recorder checks every line was read).
  Lines ~3600-4300 (guard-review-marker.sh, kit-capabilities.tsv) are very long lines: use <=350-line chunks there or the Read errors.
