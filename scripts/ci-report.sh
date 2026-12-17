#!/bin/bash
# Local CI. Runs this repo's checks on one exact commit, in a fresh clone, and posts the result to
# GitHub as the `test` status that branch protection on main requires.
#
#   scripts/ci-report.sh                 check HEAD and post the result
#   scripts/ci-report.sh <commit>        check that commit and post the result
#   scripts/ci-report.sh --dry-run [commit]   check it, post nothing
#
# Checks: scripts/ci-local.sh (incl. the PR size limit), gitleaks, html/js, formatting, the after-edit
# gate test, Playwright (no .only, no skipped or flaky tests), the coverage floor, and npm audit (high and critical block).
# Like any CI config kept in the repo, the checks and their thresholds come from the commit under test.
#
# The commit must already be pushed. Uncommitted changes are never part of the run.
set -uo pipefail

DRY=0
rev=""
for arg in "$@"; do
  case $arg in
    --dry-run) DRY=1 ;;
    -*) echo "ci-report: unknown option $arg" >&2; exit 2 ;;
    *) [ -z "$rev" ] || { echo "ci-report: give at most one commit" >&2; exit 2; }; rev=$arg ;;
  esac
done
root=$(git rev-parse --show-toplevel) || exit 1
sha=$(git -C "$root" rev-parse --verify "${rev:-HEAD}^{commit}") || exit 1
short=${sha:0:7}

post() { # post <pending|success|failure|error> <description>
  if [ "$DRY" = 1 ]; then echo "dry run, not posted: test = $1 ($2)"; return 0; fi
  (cd "$root" && gh api -X POST "repos/{owner}/{repo}/statuses/$sha" \
    -f state="$1" -f context=test -f description="$2" >/dev/null)
}

if [ "$DRY" = 0 ]; then
  (cd "$root" && gh api "repos/{owner}/{repo}/commits/$sha" >/dev/null 2>&1) \
    || { echo "ci-report: $short is not on GitHub. Push it first." >&2; exit 1; }
  git -C "$root" fetch -q origin main || { echo "ci-report: could not fetch origin/main" >&2; exit 1; }
fi
git -C "$root" rev-parse --verify -q origin/main >/dev/null \
  || { echo "ci-report: there is no origin/main to compare against" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/ci-report.XXXXXX") || exit 1
finished=0
cleanup() {
  [ "$finished" = 1 ] || post error "local CI on $short did not finish"
  rm -rf "$work"
}
trap cleanup EXIT

post pending "local CI is running on $short" || { echo "ci-report: could not post to GitHub (is gh logged in?)" >&2; exit 1; }

git clone -q --no-hardlinks "$root" "$work/repo" \
  && git -C "$work/repo" fetch -q "$root" "+refs/remotes/origin/main:refs/remotes/origin/main" \
  && git -C "$work/repo" checkout -q --detach "$sha" \
  || { echo "ci-report: could not check out $short" >&2; exit 1; }
cd "$work/repo" || exit 1
export CI=1   # Playwright then starts its own server and never reuses one serving other files

failed=""
step() { # step <name> <command...>
  local name=$1 out; shift
  if out=$("$@" 2>&1); then
    echo "PASS  $name"
  else
    echo "FAIL  $name"; printf '%s\n' "$out" | tail -25 | sed 's/^/      /'
    failed="${failed:+$failed, }$name"
  fi
}
# Playwright exits 0 when tests are skipped, so the run's own counts decide: something ran, nothing was skipped.
run_tests() {
  local report="$work/playwright.json"
  PLAYWRIGHT_JSON_OUTPUT_NAME="$report" npx playwright test --forbid-only --reporter=list,json || return 1
  jq -e '.stats.expected > 0 and .stats.skipped == 0 and .stats.unexpected == 0 and .stats.flaky == 0' "$report" >/dev/null \
    || { echo "not every test ran and passed: $(jq -c .stats "$report" 2>/dev/null)"; return 1; }
}

# The ratchet and file-size checks look at staged changes, so while they run the clone's HEAD sits
# at the merge-base with main and the whole branch is staged.
local_checks() {
  local base rc=0
  base=$(git merge-base origin/main HEAD) || return 1
  git reset -q --soft "$base" || return 1
  KIT_BASE_REF=origin/main bash scripts/ci-local.sh --no-tests || rc=$?
  git reset -q --soft "$sha" || return 1
  return "$rc"
}

# Blocks on a high or critical advisory, and also when the audit cannot run at all.
audit() {
  local json ca="$work/system-ca.pem" found
  json=$(npm audit --json 2>/dev/null)
  if ! jq -e .metadata.vulnerabilities <<<"$json" >/dev/null 2>&1 \
     && [ -z "${NODE_EXTRA_CA_CERTS:-}" ] && command -v security >/dev/null 2>&1 \
     && security find-certificate -a -p /Library/Keychains/System.keychain > "$ca" 2>/dev/null; then
    # On a network that inspects TLS, macOS trusts the proxy's certificate and Node does not.
    # Retry with the certificates from the Mac's system keychain; verification stays on.
    json=$(NODE_EXTRA_CA_CERTS="$ca" npm audit --json 2>/dev/null)
  fi
  jq -e .metadata.vulnerabilities <<<"$json" >/dev/null 2>&1 \
    || { echo "npm audit could not run (network or registry problem), so nothing was checked"; return 1; }
  found=$(jq -r '.vulnerabilities | to_entries[] | select(.value.severity == "high" or .value.severity == "critical") | "\(.value.severity)  \(.key)"' <<<"$json") || return 1
  [ -z "$found" ] || { printf '%s\n' "$found"; return 1; }
}

step "install"        npm ci
if [ -z "$failed" ]; then
  step "local checks"   local_checks   # includes the size limit
  step "secret scan"    gitleaks git --no-banner --log-opts="origin/main..HEAD" .
  step "html/js"        node scripts/check-html-js.mjs index.html
  step "formatting"     npm run format:check
  step "after-edit gate" scripts/test-check-after-edit.sh
  rm -rf coverage-raw   # coverage must come from this run, never from committed files
  step "tests"          run_tests
  step "coverage"       node scripts/check-coverage.mjs
  step "npm audit"      audit
fi

if [ -z "$failed" ]; then
  post success "local CI passed on $short" || { echo "ci-report: checks passed, but posting the result failed" >&2; exit 1; }
  finished=1
  echo "ci-report: passed on $short"
else
  desc="failed: $failed"
  post failure "${desc:0:140}"
  finished=1
  echo "ci-report: FAILED on $short ($failed)" >&2
  exit 1
fi
