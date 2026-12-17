#!/bin/bash
# Exit 0 only when the review marker is backed by a recorded review. Called by
# scripts/require-review.sh (PreToolUse) and .husky/pre-commit. A bare marker - for
# example one an agent wrote by hand - is not enough: scripts/record-review.sh must
# have recorded it, for THIS staged diff, from the code-reviewer subagent (with its
# transcript still on disk) or from a human at a terminal.
# Reviewer lanes (2.28.0, tightened 2.29.0): when .claude/review-lanes lists lanes (read from the working tree AND the index; when they differ,
# the union counts), a proof from a reviewer agent must carry a lanes= line that covers every required lane, with a lane_<lane>_agent_id and a
# lane_<lane>_transcript (still on disk) for each. A single-reviewer proof does not satisfy a project that has since turned lanes on.
# Exit: 0 backed - 1 not backed (reason on stderr)
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$ROOT" ] && cd "$ROOT" || { echo "review-proof: not inside a git repository" >&2; exit 1; }
MARKER=".claude/.review-pass"; PROOF=".claude/.review-pass.proof"; LANE_FILE=".claude/review-lanes"
fail() { echo "review-proof: $* A review is recorded by the code-reviewer subagent (or, by a human, scripts/record-review.sh --by-human)." >&2; exit 1; }
[ -r "$MARKER" ] || fail "no review marker."
[ -r "$PROOF" ] || fail "the marker has no recorded review behind it (a marker alone is not enough)."
command -v shasum >/dev/null 2>&1 || fail "shasum is not installed, so the marker cannot be verified."
get() { sed -n "s/^$1=//p" "$PROOF" | head -1; }
MARKED=$(cat "$MARKER")
CURRENT=$(git diff --cached | shasum -a 256 | cut -d' ' -f1)
case "$CURRENT" in *[!0-9a-f]*|"") CURRENT="" ;; esac
[ "${#CURRENT}" -eq 64 ] || fail "could not hash the staged diff."
[ "$(get diff_sha256)" = "$MARKED" ] || fail "the recorded review is for a different diff than the marker."
[ "$MARKED" = "$CURRENT" ] || fail "the staged changes differ from the reviewed ones."
# The lanes this project requires (the same reading as the recorder): working tree and index, union; an unusable list fails closed.
SEEN=""
lane_names() { # lane_names <text>: adds every lane the text names to SEEN; an unknown name refuses
  local ln l
  while IFS= read -r ln || [ -n "$ln" ]; do
    l=$(printf '%s' "$ln" | sed 's/#.*//; s/^[[:space:]]*//; s/[[:space:]]*$//' | tr -d '\r')
    [ -n "$l" ] || continue
    case $l in correctness|security|tests) ;; *) fail "$LANE_FILE names an unknown lane '$l'." ;; esac
    case " $SEEN " in *" $l "*) ;; *) SEEN="$SEEN $l" ;; esac
  done <<KIT_LANE_TXT
$1
KIT_LANE_TXT
}
if [ -e "$LANE_FILE" ] || [ -L "$LANE_FILE" ]; then
  { [ -L "$LANE_FILE" ] || [ ! -f "$LANE_FILE" ]; } && fail "$LANE_FILE is a symlink or not a regular file."
  [ -r "$LANE_FILE" ] || fail "$LANE_FILE is not readable."
  lane_names "$(cat "$LANE_FILE")"
fi
LMODE=$(git ls-files -s -- "$LANE_FILE" 2>/dev/null | awk 'NR==1{print $1}')
if [ -n "$LMODE" ]; then
  case $LMODE in 100644|100755) ;; *) fail "$LANE_FILE in the index is a symlink or not a regular file." ;; esac
  LTXT=$(git show ":$LANE_FILE" 2>/dev/null) || fail "$LANE_FILE in the index is not readable."
  lane_names "$LTXT"
fi
REQ=""
if [ -n "$SEEN" ]; then REQ="correctness"; for l in $SEEN; do [ "$l" = correctness ] || REQ="$REQ $l"; done; fi
case "$(get agent_type)" in
  human) ;;   # break-glass: a human at a terminal recorded the full review (it also cleared any pending lane records)
  code-reviewer|code-reviewer-security|code-reviewer-tests)
    T=$(get transcript)
    { [ -n "$T" ] && [ -r "$T" ]; } || fail "the reviewer's transcript recorded in the proof is missing."
    [ -n "$(get agent_id)" ] || fail "the proof names no reviewer run (agent_id)."
    if [ -n "$REQ" ]; then
      PL=",$(get lanes),"
      [ "$PL" != ",," ] || fail "this project requires reviewer lanes ($REQ) but the proof names none (lanes=)."
      for l in $REQ; do
        case "$PL" in *",$l,"*) ;; *) fail "the proof does not cover the required lane '$l' (lanes=$(get lanes))." ;; esac
        [ -n "$(get "lane_${l}_agent_id")" ] || fail "the proof names no reviewer run for lane '$l' (lane_${l}_agent_id)."
        LT=$(get "lane_${l}_transcript")
        { [ -n "$LT" ] && [ -r "$LT" ]; } || fail "the transcript recorded in the proof for lane '$l' is missing."
      done
    fi ;;
  *) fail "the proof names an unknown reviewer type." ;;
esac
exit 0
