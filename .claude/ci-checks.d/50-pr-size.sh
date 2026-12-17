#!/bin/bash
# The 1,000-line review-size limit (docs/QUALITY_STANDARD.md §5), run locally.
#
# Counts what this branch would add to main: merge-base with origin/main -> the index, so it gives
# the same answer in pre-commit (staged change included) and in pre-push. A file is left out only
# while its content is byte-for-byte what the Governance Kit installed (.claude/.kit-installed-hashes),
# so a Kit upgrade does not trip the limit but a hand edit to a Kit script still counts.
set -uo pipefail
LIMIT=1000
HASHES=.claude/.kit-installed-hashes

base=$(git merge-base origin/main HEAD 2>/dev/null) \
  || { echo "pr-size: SKIPPED - no origin/main to compare against"; exit 0; }

sha256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi | cut -d' ' -f1; }
recorded=$(git show ":$HASHES" 2>/dev/null || true)
numstat=$(git -c core.quotePath=false diff --cached --no-renames --numstat "$base") \
  || { echo "pr-size: could not read the diff" >&2; exit 1; }

counted=0
kit=0
while IFS=$'\t' read -r add del path; do
  [ -n "$path" ] || continue
  [ "$add" = "-" ] && continue   # binary
  lines=$((add + del))
  want=$(printf '%s\n' "$recorded" | awk -v p="$path" '$1 == p { print $2; exit }')
  if [ -n "$want" ] && have=$(git cat-file blob ":$path" 2>/dev/null | sha256) && [ "$have" = "$want" ]; then
    kit=$((kit + lines))
  else
    counted=$((counted + lines))
  fi
done <<< "$numstat"

if [ "$counted" -gt "$LIMIT" ]; then
  echo "pr-size: this branch changes $counted lines against main, over the $LIMIT-line limit ($kit more are unmodified Kit files, not counted). Split it." >&2
  exit 1
fi
echo "pr-size: ok - $counted of $LIMIT lines ($kit more are unmodified Kit files, not counted)"
