#!/bin/bash
# Companion to reviewer-canary.heavy.sh: fails when no passing canary run is on record or the last one is too old.
# Fast, so it can run in the pre-push hook and the full local CI. Opt-in with --with=canary (copied to
# .claude/ci-checks.d/51-canary-fresh.slow.sh). The record is .claude/.canary-last-run, written ONLY by a passing
# reviewer-canary.heavy.sh; the guard hook blocks agent writes to it. Maximum age: 30 days, or the number of days in
# .claude/canary/max-age-days. A record dated in the future is refused (clock error or tampering).
# The fix is always the same: run `bash .claude/ci-checks.d/50-reviewer-canary.heavy.sh` (about ten minutes, billed) and push again.
set -u
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "canary-fresh: not inside a git repository" >&2; exit 1; }
fail() { echo "canary-fresh: $* Run: bash .claude/ci-checks.d/50-reviewer-canary.heavy.sh" >&2; exit 1; }
MAX=30
if [ -r .claude/canary/max-age-days ]; then
  V=$(sed 's/#.*//' .claude/canary/max-age-days | tr -d '[:space:]')
  printf '%s' "$V" | grep -Eq '^[0-9]+$' && [ "$V" -gt 0 ] && MAX=$V
fi
# On a GitHub Actions runner there is no local record. The proof there is GitHub's own history: the last successful run of
# .github/workflows/kit-canary.yml on the default branch (the step needs GH_TOKEN and `actions: read`). Anything unreadable fails.
if [ "${GITHUB_ACTIONS:-}" = true ]; then
  hfail() { echo "canary-fresh: $* Start the kit-canary workflow on the default branch." >&2; exit 1; }
  R=${GITHUB_REPOSITORY:-}
  printf '%s' "$R" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || hfail "GITHUB_REPOSITORY is not owner/name."
  for t in gh jq; do command -v "$t" >/dev/null 2>&1 || hfail "$t is not installed."; done
  B=$(gh api "repos/$R" --jq .default_branch 2>/dev/null) || B=""
  printf '%s' "$B" | grep -Eq '^[A-Za-z0-9_./-]+$' || hfail "cannot read the default branch (is GH_TOKEN set, with actions: read?)."
  J=$(gh api "repos/$R/actions/workflows/kit-canary.yml/runs?branch=$B&status=success&per_page=20" 2>/dev/null) || hfail "cannot read the canary runs (is GH_TOKEN set, with actions: read?)."
  # `branch=` matches the run's branch NAME only (a tag of the same name matches too), so a run counts only when it is this repository's kit-canary file, started by
  # the schedule or by hand, on a commit that is on the default branch, and its `canary` job really succeeded (a skipped job does not count).
  RUNS=$(printf '%s' "$J" | jq -r --arg r "$R" '.workflow_runs[] | select((.event=="schedule" or .event=="workflow_dispatch") and .head_repository.full_name==$r and (.path|split("@")[0])==".github/workflows/kit-canary.yml") | "\(.id) \(.head_sha) \(.created_at|fromdateiso8601)"' 2>/dev/null) || RUNS=""
  EPOCH=""
  while read -r id sha ep; do
    printf '%s %s %s' "$id" "$sha" "$ep" | grep -Eq '^[0-9]+ [0-9a-f]{40} [0-9]+$' || continue
    git merge-base --is-ancestor "$sha" "refs/remotes/origin/$B" 2>/dev/null || continue   # the full ref: a pushed tag named origin/<branch> must not stand in for it
    gh api "repos/$R/actions/runs/$id/jobs" 2>/dev/null | jq -e 'any(.jobs[]; .name=="canary" and .conclusion=="success")' >/dev/null 2>&1 || continue
    EPOCH=$ep; break
  done <<KIT_CANARY_RUNS
$RUNS
KIT_CANARY_RUNS
  [ -n "$EPOCH" ] || hfail "no successful canary run is on the default branch."
  [ "$EPOCH" -le "$(( $(date +%s) + 300 ))" ] || hfail "the canary run is dated in the future."
  AGE=$(( ($(date +%s) - EPOCH) / 86400 ))
  [ "$AGE" -le "$MAX" ] || hfail "the last successful canary run was $AGE days ago (limit $MAX)."
  echo "canary-fresh: last successful canary run on $B $AGE day(s) ago (limit $MAX)"
  exit 0
fi
[ -r .claude/.canary-last-run ] || fail "no passing reviewer canary run is on record."
EPOCH=$(sed -n 's/^epoch=//p' .claude/.canary-last-run | head -1)
printf '%s' "$EPOCH" | grep -Eq '^[0-9]+$' || fail "the canary record is unreadable."
NOW=$(date +%s)
[ "$EPOCH" -le "$((NOW + 300))" ] || fail "the canary record is dated in the future."
AGE=$(( (NOW - EPOCH) / 86400 ))
[ "$AGE" -le "$MAX" ] || fail "the last passing canary run was $AGE days ago (limit $MAX)."
echo "canary-fresh: last passing run $AGE day(s) ago (limit $MAX)"
