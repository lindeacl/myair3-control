#!/bin/bash
# PreToolUse guard for the review gate. Registered for Write|Edit|MultiEdit|NotebookEdit
# for Bash and for Read|Grep|Glob. Five rules:
#  1. DENY (exit 2): an agent may not write the review marker or its proof, nor the
#     density-pass marker, nor run scripts/record-review.sh. Only the harness (SubagentStop hook) and a human at a
#     terminal record reviews. Since 2.29.0 the same hard block covers the readiness verdict and the dashboard run record
#     (see the State files case below), which only the readiness report and the run recorder write.
#  2. ASK: an agent may not quietly change the gate itself. An edit to .claude/settings.json,
#     the git hooks in .husky/, the gate scripts, any agent file (.claude/agents/*.md: a file that declares a code-reviewer* name would be taken for a
#     reviewer), a reviewer's agent-memory folder (it is loaded into the reviewer's prompt; the reviewer itself writes its own folder freely), the model-pin
#     floor, .claude/readiness-na, .claude/web-surface, or the defect log / density config / trend override makes Claude Code stop and ask the USER, instead of proceeding. (Rule 2 is a
#     prompt, not a block: the user can approve a legitimate change.)
#  3. The code-reviewer subagent only REPORTS and has no shell (2.24.0): any Bash call from it is denied, and its file-tool
#     writes are denied except to its own agent memory. (Before 2.24.0 a long deny list tried to tell its harmless shell
#     commands from harmful ones; a list of text patterns has no end, so it was removed. The reviewer reads what
#     scripts/prepare-review.sh wrote into .claude/review-input/ instead.)
#  4. ASK before an agent writes a HUMAN-APPROVAL marker (.push-approved, .merge-approved-N,
#     .infra-approved-<hash>, .infra-plan-reviewed-<hash>). Those markers mean "the user
#     confirmed this exact action"; with this rule Claude Code's permission prompt becomes that
#     confirmation instead of the agent's say-so. Exempt a family (push, merge, infra) by listing
#     it in .claude/approval-prompts.off; that file is itself a gate file (editing it asks).
#  5. The code-reviewer's Read, Grep and Glob stay inside this project: a path or pattern outside it (after symlinks and brace patterns are resolved), with a .. component
#     anywhere (also inside braces), starting with ~, or naming the canary hint folder is denied (registered for Read|Grep|Glob, and fail-closed like the others).
# Fails closed (exit 2) when it cannot read the call.
# Limit: Bash is matched on the command TEXT, so an obfuscated command (variables,
# encodings, an interpreter reading the name from elsewhere) is not caught. This stops the
# shortcut, not a determined bypass; the OS sandbox does (see agent-governance-kit.md "How
# it fits together"). Rule 2 on Bash only looks for a write-like word next to a gate path.
# Rule 1 on Bash is by NAME, with one tiny exemption: a command of a fixed read-only shape (cat, ls, grep, test -f, git log ...,
# with nothing but plain characters and no quotes; see read_only_cmd) may name a marker or a recorder script.
command -v jq >/dev/null 2>&1 || { echo "Blocked: jq is not installed, so the review-marker guard cannot read this call." >&2; exit 2; }
# Run dashboard (2.26.0): a best-effort, synchronous report of a DENY of this guard (it never changes a decision, an exit code or a message, but it does run in the gate; silent; reads no stdin).
KIT_SD=$(cd "$(dirname "$0")" 2>/dev/null && pwd)   # absolute, before kit_enter_worktree changes the folder
kit_event() { [ "${KIT_DASHBOARD:-}" = off ] && return 0; local _d=$KIT_SD; [ -n "$_d" ] && [ -f "$_d/kit-run-record.sh" ] && { bash "$_d/kit-run-record.sh" event "$@" </dev/null >/dev/null 2>&1 || true; }; return 0; }
INPUT=$(cat)
TOOL=$(printf '%s' "$INPUT" | jq -er '.tool_name | select(type == "string")') \
  || { echo "Blocked: hook input has no readable tool name, so the review-marker guard cannot check it." >&2; exit 2; }
AGENT=$(printf '%s' "$INPUT" | jq -r '.agent_type // empty' 2>/dev/null)
# The reviewer and its lane agents (reviewer lanes, 2.28.0) are all restricted alike: no shell, no project writes, reads inside the project.
is_reviewer() { case $AGENT in code-reviewer|code-reviewer-security|code-reviewer-tests) return 0 ;; esac; return 1; }
# The same file under another spelling (a doubled slash, a /./ segment, a x/../ detour) must not slip past a name match (2.29.0 review): the raw text and this normal form are both judged.
norm_path() { # norm_path <path>: repeated slashes as one, . components dropped, .. resolved against the component before it (by text: no symlink is followed), a trailing slash dropped
  printf '%s' "$1" | awk 'BEGIN { RS = "\001" } { n = split($0, a, "/"); abs = (substr($0, 1, 1) == "/"); m = 0
    for (i = 1; i <= n; i++) { s = a[i]; if (s == "" || s == ".") continue
      if (s == "..") { if (m > 0 && st[m] != "..") m--; else if (!abs) st[++m] = ".."; continue }
      st[++m] = s }
    out = (abs ? "/" : ""); for (i = 1; i <= m; i++) out = out (i > 1 ? "/" : "") st[i]; printf "%s", out }'
}
norm_cmd() { # norm_cmd <command text>: the same for a command line: // as /, /./ dropped, and x/../ removed (x is any word that is not itself . or ..)
  printf '%s' "$1" | sed -E ':a
s#//+#/#g
s#/\./#/#g
s#/([^/. [:space:]][^/ [:space:]]*|\.[^/. [:space:]][^/ [:space:]]*|\.\.[^/ [:space:]]+)/\.\./#/#g
ta'
}
# A backslash at the end of a line continues the command in the shell. The rules read text line by line, so judge the command a second
# time with those continuations joined, and take the stricter answer: any deny wins, then any ask (2.23.5).
if [ -z "${GUARD_JOINED:-}" ] && printf '%s' "$INPUT" | jq -e '(.tool_input.command | type == "string") and (.tool_input.command | contains("\\\n"))' >/dev/null 2>&1; then
  INPUT_J=$(printf '%s' "$INPUT" | jq -c '.tool_input.command |= (split("\\\n") | join(""))' 2>/dev/null) || { echo "Blocked: the review-marker guard could not join the line continuations of this command." >&2; exit 2; }
  # The two passes run side by side, so the worst-case time stays that of one pass, and any failure of a pass is a deny.
  GJ_T=$(mktemp -d) || { echo "Blocked: the review-marker guard could not start its second pass." >&2; exit 2; }
  GJ_P1=; GJ_P2=
  trap 'rm -rf "$GJ_T"' EXIT
  trap 'kill "$GJ_P1" "$GJ_P2" 2>/dev/null; exit 2' TERM INT HUP
  printf '%s' "$INPUT" | GUARD_JOINED=1 /bin/bash "$0" >"$GJ_T/o1" 2>"$GJ_T/e1" & GJ_P1=$!
  printf '%s' "$INPUT_J" | GUARD_JOINED=1 /bin/bash "$0" >"$GJ_T/o2" 2>"$GJ_T/e2" & GJ_P2=$!
  wait "$GJ_P1"; R1=$?; wait "$GJ_P2"; R2=$?
  trap 'exit 2' TERM INT HUP
  if [ "$R1" -ne 0 ] || [ "$R2" -ne 0 ]; then
    if [ "$R1" -ne 0 ]; then cat "$GJ_T/e1" >&2; else cat "$GJ_T/e2" >&2; fi
    rm -rf "$GJ_T"; exit 2
  fi
  O1=$(cat "$GJ_T/o1"); O2=$(cat "$GJ_T/o2"); rm -rf "$GJ_T"
  [ -n "$O1" ] && { printf '%s\n' "$O1"; exit 0; }
  [ -n "$O2" ] && { printf '%s\n' "$O2"; exit 0; }
  exit 0
fi
reviewer_tree() { # in a worktree session (2.36.0) the reviewer works in that tree: change to it (only for the reviewer's own rules below)
  [ -f "$KIT_SD/git-scope.sh" ] && . "$KIT_SD/git-scope.sh" && command -v kit_enter_worktree >/dev/null 2>&1 || return 0
  kit_enter_worktree "$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)"
}
reviewer_deny() { echo "Blocked: the code-reviewer only reports; it must not modify the project. Report the finding with file:line and the fix, end with REVIEW-VERDICT: FAIL if it is Critical, and let the author agent change the code." >&2; kit_event guard.review-marker block "the code-reviewer tried to modify the project"; exit 2; }
# Human-approval markers: <family>|<path regex>. The prompt can be switched off per family.
approval_family() { # prints the family of an approval-marker path, or nothing
  case $1 in
    *.claude/.push-approved|.claude/.push-approved) echo push ;;
    *.claude/.merge-approved-*|.claude/.merge-approved-*) echo merge ;;
    *.claude/.infra-approved-*|.claude/.infra-plan-reviewed-*|.claude/.infra-approved-*|.claude/.infra-plan-reviewed-*) echo infra ;;
  esac
}
approval_prompt_off() { # approval_prompt_off <family>
  [ -r .claude/approval-prompts.off ] && sed 's/#.*//' .claude/approval-prompts.off | tr ',' ' ' | grep -qw "$1"
}
approval_ask() { # approval_ask <family> <what>
  approval_prompt_off "$1" && return 0
  jq -n --arg r "This writes a human-approval marker ($1: $2). Write it only after the user has explicitly confirmed this exact action in this conversation. This prompt is the check that they did." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  exit 0
}
deny() { echo "Blocked: that file is a governance marker recorded by the harness or by the gate's own script - the review marker by the code-reviewer subagent finishing (or a human running scripts/record-review.sh --by-human), the PR review marker the same way (scripts/record-pr-review.sh), the density pass by a passing scripts/defect-density.sh --enforce, the mutation record by a passing scripts/ci-local.sh --heavy, the canary record by a passing reviewer canary run, the readiness verdict by the readiness report, the dashboard run record by the Kit's run recorder. Do not write it, edit it, or run record-review.sh yourself. Delegate to the code-reviewer subagent / run the real check." >&2; kit_event guard.review-marker block "that file is a governance marker or a recorder"; exit 2; }
ask() {
  jq -n --arg r "This changes the governance gate itself ($1). Confirm with the user before changing it." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$r}}'
  exit 0
}
# A command that only READS may name a marker or a recorder script: `cat .claude/.review-pass.proof`, `test -f ...`,
# `grep -n record-review scripts/x.sh | head`, `git log -- ...`. Everything else that names one stays denied. This is a
# deliberately TINY fixed shape, not a general "is this safe" analysis (an allow-list of verbs, or of quoted text, is not safe
# under both bash and zsh): the whole command may contain ONLY letters, digits, spaces and . _ / : @ % + , * ? - (and | between
# simple commands). No quote of any kind (a quoted piece can sit INSIDE an option word: `--o'utput=...'`), and no $ ( ) { } [ ] < > = ;
# & ! ~ # ^ \ or backtick, so nothing can expand, substitute, redirect, assign a variable or open a subshell. The first verb must be one
# that cannot run code from its own arguments; for git every option must be on a short fixed list (git accepts abbreviated options,
# so a deny-list by prefix is not safe). Checked on the lower-cased command, in the C locale.
# LIMITS: every other rule here is a literal-text deny list over the command, so the shell's own quoting, encoding (ANSI-C $'\x..'),
# variables, aliases, eval and `sh -c` can step around it. It catches honest mistakes and the obvious forms, not a determined agent.
# A name the shell BUILDS (a glob, a variable, brace expansion, $(printf ...)) is not seen. Exemptions are whole-command shapes only
# (read_only_cmd, carrier_shape); a command that names a marker and is neither asks, a multi-line one included. So: awk / xxd /
# python run against a gate file asks (the code-reviewer is denied them), and a commit or PR text outside the fixed shape (a $(cat <<EOF)
# message, backticks or $ in the text, scripts/pr-open.sh bodies, `[ -f <marker> ] && ...`) asks when it names a marker.
read_only_cmd() ( # read_only_cmd <command text>: exit 0 only for that shape
  set -f
  export LC_ALL=C
  c=$(printf '%s' "$1" | sed -E 's/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g')
  case $c in ""|*$'\n'*|*$'\r'*) exit 1 ;; esac
  case $c in *[!A-Za-z0-9\ ._/:@%+,*?\|-]*) exit 1 ;; esac
  first=1
  while IFS= read -r seg; do
    set -- $seg
    [ $# -gt 0 ] || exit 1
    v=$1
    if [ "$first" -eq 1 ]; then
      case $v in
        cat|ls|head|tail|wc|grep|stat|diff|cmp|shasum|echo) ;;
        test) for a in "$@"; do case $a in -v|-R) exit 1 ;; esac; done ;;
        git) case ${2:-} in log|show|diff|status|check-ignore|ls-files|rev-parse|blame|cat-file) ;; *) exit 1 ;; esac
             shift 2
             for a in "$@"; do
               case $a in
                 --oneline|--stat|--name-only|--name-status|--cached|--staged|--short|--porcelain|--no-color|--) ;;
                 -[0-9]|-[0-9][0-9]|-U[0-9]|-U[0-9][0-9]|-n|-p|-s) ;;
                 -*) exit 1 ;;
               esac
             done ;;
        gh) case "${2:-} ${3:-}" in "pr view"|"pr list"|"pr diff"|"pr status"|"pr checks"|"issue view"|"issue list") ;; *) exit 1 ;; esac ;;
        *) exit 1 ;;
      esac
    else
      case $v in head|tail|wc|grep|diff|cmp) ;; *) exit 1 ;; esac
    fi
    first=0
  done < <(printf '%s\n' "$c" | tr '|' '\n')
  [ "$first" -eq 0 ]
)
# Fixed whole-command shapes that may NAME an approval marker without asking (2.23.1): a single plain `git commit ... -m "text"`, a
# single `gh pr|issue create|edit|comment|review|close|reopen ... --title/--body "text"`, or a plain `rm [-f] <marker files>`. The match
# is on the WHOLE command (bash's =~ anchors to the string, never to a line), the text may not hold a backslash, `$`, backtick or its
# own closing quote, and nothing may follow it, so no second command, newline, quote pair or substitution can ride along. Everything
# else that names a marker asks.
carrier_shape() ( # carrier_shape <raw command>: exit 0 only for those shapes
  export LC_ALL=C
  c=$1
  q=$'\x27'
  opt='(-[A-Za-z]+|--[a-z][a-z-]*)'
  dq='"[^"$`\\]*"'
  sq="$q[^$q\\\\]*$q"
  msg="($dq|$sq)"
  re="^git commit( $opt)* (-[A-Za-z]*m|--message) $msg( ($opt|(-[A-Za-z]*m|--message) $msg))*\$"
  [[ $c =~ $re ]] && exit 0
  re="^gh (pr|issue) (create|edit|comment|review|close|reopen)( ($opt|[A-Za-z0-9_.:#@-]+|(--title|--body|--comment|--message|-t|-b|-c|-m) $msg))*\$"
  [[ $c =~ $re ]] && exit 0
  mk='[A-Za-z0-9._/-]*\.(push-approved|merge-approved-[A-Za-z0-9._-]+|infra-approved-[A-Za-z0-9._-]+|infra-plan-reviewed-[A-Za-z0-9._-]+)'
  re="^rm( -[A-Za-z]+)* $mk( $mk)*\$"
  [[ $c =~ $re ]] && exit 0
  exit 1
)
# Gate files whose quiet modification would switch a check off.
GATE_PATHS='(^|/)(\.claude/(settings(\.local)?\.json|approval-prompts\.off|model-pins\.floor|agents/.+\.md|ci-checks\.d/[^/ ]+|(test|lint|format|audit|security|sast|iac|supply-chain|containers|trufflehog|gitleaks|coverage|mutation|skipped-tests|kit-verify)-command|coverage-floor|audit-cadence|audit-cadence-required|pr-template-required|audit-accepted|mutation-max-age-days|max-file-lines|size-allow|focused-tests\.allow|commit-msg-pattern|\.kit-(decisions|enabled-checks|installed-hashes)|kit-local-owned|security-paths|semgrep-config|semgrep-packs|dast-url|dast-strict|dast-openapi|dast-active|nuclei-severity|nuclei-image|headers-url|required-headers|owasp-lists|review-lanes|readiness-na|web-surface|dependency-notes\.md|licence-allow|install-scripts\.allow|allowed-registries|pii-allow|sri-allow|trivy-image|canary/[^/ ]+|canary-results\.jsonl|protected-branches|require-slow-pass|diff-tests\.allow|diff-tests-min-lines|infra-gate\.patterns|infra-gate\.plan-required\.patterns|ratchet-waivers\.md|secret-files\.allow|release-pattern|defects\.jsonl|defect-density\.config\.json|density-history\.jsonl|\.trend-audit-override-[0-9a-f]+)|\.husky/(pre-commit|post-commit|pre-push|commit-msg)|scripts/(require-review|require-push-approval|require-merge-approval|require-infra-approval|git-scope|guard-review-marker|record-review|record-pr-review|prepare-review|pr-head|verify-review-proof|ci-local|check-model-pins|detect-test-command|check-diff-size|require-release-density|require-trend-audit|defect-density|density-trend-audit|count-kloc|lint-and-test|log-defect|init-defect-density-baseline|pr-open|pr-diff|detect-provider|track-merge-for-audit|check-secret-files|check-ratchets|check-focused-tests|check-file-size|check-commit-msg|check-security-patterns|security-sensitive|check-secrets-staged|check-pii|check-diff-tests|check-sri|check-new-dependencies|check-audit-freshness|check-pr-template|check-allowlist-expiry|kit-run-record)\.sh|\.git/(config|hooks/[^/ ]+)|\.gitleaks\.toml|\.gitleaksignore|\.trivyignore|osv-scanner\.toml|\.semgrep/[^/ ]+|stryker(\.[a-z0-9_-]+)*\.conf(ig)?\.(json|js|mjs|cjs))$'
case $TOOL in
  Write|Edit|MultiEdit|NotebookEdit)
    P=$(printf '%s' "$INPUT" | jq -r '(.tool_input.file_path // .tool_input.notebook_path // empty) | select(type == "string")')
    OWNMEM=0
    if is_reviewer; then
      # A path that is not in its simplest form (.., ./ or // inside it) can name another place than its text says: refuse it.
      case "$P/" in */../*|*/./*|*//*|../*|./*) reviewer_deny ;; esac
      # Only THIS project's memory folder: relative, under the project root the hook runs in (the hook command cds there), or under the
      # session's work tree (2.36.0).
      WT=$(reviewer_tree >/dev/null 2>&1; pwd)
      case $P in .claude/agent-memory/"$AGENT"/*|"$PWD"/.claude/agent-memory/"$AGENT"/*|"${WT:-$PWD}"/.claude/agent-memory/"$AGENT"/*) ;; *) reviewer_deny ;; esac
      OWNMEM=1
    fi
    # Case-insensitive filesystems (the macOS default) treat .claude/.REVIEW-PASS as the marker, so match on lower case.
    PL=$(printf '%s' "$P" | tr '[:upper:]' '[:lower:]')
    PN=$(norm_path "$P"); PLN=$(printf '%s' "$PN" | tr '[:upper:]' '[:lower:]')   # the normal form of the path (2.29.0 review): .claude//.readiness, .claude/./.readiness and .claude/x/../.readiness name the same file
    # State files (2.29.0): the readiness verdict is written only by the readiness report, the dashboard run record only by the run recorder (write block only: no gate reads them).
    for PLX in "$PL" "$PLN"; do
      case $PLX in *.review-pass|*.review-pass.proof|*.pr-review-pass-*|*.density-pass-*|*.mutation-last-run|*.canary-last-run|*.slow-pass|*/review-input/*|review-input/*|*.review-lanes.d|*.review-lanes.d/*|*.claude/.readiness|*.claude/.readiness.*|*.claude/dashboard/runs.jsonl|*.claude/dashboard/runs.jsonl.*) deny ;; esac
    done
    # A reviewer writing its OWN memory folder is the one write of its that is not asked about; everyone else asks for a gate file, and for a
    # reviewer's memory folder (what is written there is loaded into the reviewer's prompt, so a non-reviewer writing it can steer the review).
    if [ "$OWNMEM" -eq 0 ]; then
      for PX in "$P" "$PN"; do printf '%s' "$PX" | grep -qiE "$GATE_PATHS" && ask "$P"; done
      for PLX in "$PL" "$PLN"; do
        case $PLX in *agent-memory*/code-reviewer*) ask "$P (a reviewer's memory folder is loaded into the reviewer's prompt)" ;; esac
      done
    fi
    for PLX in "$PL" "$PLN"; do FAM=$(approval_family "$PLX"); [ -n "$FAM" ] && approval_ask "$FAM" "$P"; done ;;
  Read|Grep|Glob)
    # Rule 5: the code-reviewer's own file reads stay inside THIS project. It has no shell, but Read, Grep and Glob can name any path, and
    # the canary hints (REVIEWER_CANARY.md: what the reviewer is expected to find, in the state folder outside the repository) are an
    # answer key it must not see. So for the reviewer every path or glob pattern it names (Read file_path; Grep path and glob; Glob pattern and path)
    # must be relative (to the project, where the hook runs) or absolute under the project root, must not start with ~ (a ~ later in a name is a plain character),
    # must have no .. component anywhere (the start, the end, or inside braces), and nothing may name the canary-hints folder. A brace pattern ({a,b}) is
    # expanded here (at most 256 results; a group that holds / or .. is refused, as are unbalanced braces, a value over 1024 bytes and over 600 expansion steps) and every result is judged on its own, so `/etc/{passwd,x}` and `{..,x}/y`
    # are refused. A . component is dropped (`.` and `./src` are the project). An existing path is also resolved through symlinks (the literal part before the
    # first glob character for a pattern) and must stay under the project's physical path (an absolute path that is outside by its text only because of a linked folder such as /var -> /private/var passes when it resolves into the project). An empty or `/` project root refuses every read (a root that is
    # everything confines nothing). Anything else, and a call this guard cannot read, is refused. Other agents are not restricted here.
    # LIMIT: a glob character in the middle of a pattern is not resolved (`a/*/b` through a symlink that the star matches is not followed).
    if is_reviewer; then
      reviewer_read_deny() { echo "Blocked: the code-reviewer reads only files inside this project (a path outside it, one with a .. component anywhere (a brace pattern included), one that starts with ~, a brace pattern that holds / or .., or the canary hint folder is refused). Use an absolute path under ${CPDR:-the project root}, or a relative one, with no .. in it." >&2; kit_event guard.review-marker block "the code-reviewer read outside the project"; exit 2; }
      case $TOOL in
        Read) RFILT='[.tool_input.file_path] | map(select(. != null))' ;;
        Grep) RFILT='[.tool_input.path, .tool_input.glob] | map(select(. != null))' ;;
        *)    RFILT='[.tool_input.pattern, .tool_input.path] | map(select(. != null))' ;;
      esac
      # every named value must be a string (anything else is refused), and is read NUL-separated so a newline inside a path cannot split it
      # The length cap comes first (2.29.1): nothing below, in the shell, ever works on a longer value. Bytes are counted (LC_ALL=C), which also keeps ${s:i:1} cheap.
      printf '%s' "$INPUT" | jq -e "$RFILT"' | all(type == "string" and utf8bytelength <= 1024)' >/dev/null 2>&1 || reviewer_read_deny
      reviewer_tree   # relative paths and symlinks are judged in the tree the reviewer works in; the project folder stays allowed (CPDR)
      export LC_ALL=C
      PHYS=$(pwd -P 2>/dev/null || true); CPDR=${CLAUDE_PROJECT_DIR:-}; CPRAW=$CPDR; while [ "${CPDR%/}" != "$CPDR" ]; do CPDR=${CPDR%/}; done
      CPHYS=; case $CPDR in /?*) CPHYS=$(cd -P "$CPDR" 2>/dev/null && pwd -P) || CPHYS= ;; esac
      # no usable project root (empty, or / itself, in the working folder or in CLAUDE_PROJECT_DIR) means no confinement is possible: refuse
      case $PWD in ''|/) reviewer_read_deny ;; esac
      case $PHYS in ''|/) reviewer_read_deny ;; esac
      [ -z "$CPRAW" ] || [ -n "$CPDR" ] || reviewer_read_deny
      RV_X=()
      rv_expand() { # rv_expand <string>: appends the brace expansions of <string> to RV_X; fails when a group holds / or .. or there are over 256 results
        local s=$1 n=${#1} i j c depth start=-1 end=-1 pre post body alt
        RV_CALLS=$((RV_CALLS+1)); [ "$RV_CALLS" -le 600 ] || return 1   # a bound on the work itself, not only on the number of results
        pre=${s%%\{*}; i=${#pre}   # straight to the first {
        while [ "$i" -lt "$n" ]; do
          c=${s:i:1}
          if [ "$c" = '{' ]; then
            depth=1; j=$((i+1)); end=-1
            while [ "$j" -lt "$n" ]; do
              c=${s:j:1}
              case $c in '{') depth=$((depth+1)) ;; '}') depth=$((depth-1)); if [ "$depth" -eq 0 ]; then end=$j; break; fi ;; esac
              j=$((j+1))
            done
            if [ "$end" -ge 0 ]; then start=$i; break; fi
          fi
          i=$((i+1))
        done
        if [ "$start" -lt 0 ]; then RV_X[${#RV_X[@]}]=$s; [ "${#RV_X[@]}" -le 256 ]; return; fi
        pre=${s:0:start}; body=${s:start+1:end-start-1}; post=${s:end+1}
        case $body in */*|*..*) return 1 ;; esac
        alt=; depth=0; i=0; n=${#body}
        while [ "$i" -lt "$n" ]; do
          c=${body:i:1}
          case $c in
            '{') depth=$((depth+1)); alt=$alt$c ;;
            '}') depth=$((depth-1)); alt=$alt$c ;;
            ',') if [ "$depth" -eq 0 ]; then rv_expand "$pre$alt$post" || return 1; alt=; else alt=$alt$c; fi ;;
            *) alt=$alt$c ;;
          esac
          i=$((i+1))
        done
        rv_expand "$pre$alt$post"
      }
      rv_norm() { # rv_norm <path>: repeated slashes as one, . components dropped (an absolute path stays absolute)
        local t
        t=$(printf '%s' "$1" | sed -e 's#//*#/#g' -e ':a' -e 's#/\./#/#g' -e 'ta' -e 's#^\./##' -e 's#/\.$##')
        case $1 in /*) [ -n "$t" ] || t=/ ;; esac
        printf '%s' "$t"
      }
      rv_under() { # rv_under <absolute path> <root>...: 0 when the path is one of the roots or below one (a root that is empty or / counts for nothing)
        local p=$1 r; shift
        for r in "$@"; do case $r in /?*) case $p in "$r"/*|"$r") return 0 ;; esac ;; esac; done
        return 1
      }
      rv_phys() { # rv_phys <path>: prints the physical path (symlinks followed) of something that exists; nothing when it does not; LOOP after 20 links
        local p=$1 d b t i=0
        case $p in /*) ;; *) p=./$p ;; esac
        [ -e "$p" ] || [ -L "$p" ] || return 0
        while [ -L "$p" ]; do
          [ "$i" -lt 20 ] || { printf 'LOOP'; return 0; }
          t=$(readlink "$p") || return 0
          case $t in /*) p=$t ;; *) p=$(dirname "$p")/$t ;; esac
          i=$((i+1))
        done
        if [ -d "$p" ]; then ( cd -P "$p" 2>/dev/null && pwd -P ); return 0; fi
        [ -e "$p" ] || return 0
        d=$(dirname "$p"); b=$(basename "$p")
        d=$(cd -P "$d" 2>/dev/null && pwd -P) || return 0
        printf '%s/%s' "${d%/}" "$b"
      }
      rv_check() { # rv_check <value>: refuses (exit 2) anything but a path inside the project
        local RV=$1 RVL E EN T PP LEX
        [ "${#RV}" -le 1024 ] || reviewer_read_deny   # a bound on hostile input, before anything else
        case $RV in *$'\n'*|*$'\r'*) reviewer_read_deny ;; esac
        RVL=$(printf '%s' "$RV" | tr '[:upper:]' '[:lower:]')
        case $RVL in *canary-hint*|*canary_hint*) reviewer_read_deny ;; esac
        RV=${RV//\\/}   # a backslash can escape a dot or a slash in a glob: judge the text without them
        T=${RV//[!\{]/}; [ "${#T}" -le 64 ] || reviewer_read_deny   # at most 64 opening braces
        # unbalanced braces are refused here, before any expansion: an unmatched { would be rescanned to the end of the string on every call
        T=0; E=${RV//[!\{\}]/}
        for (( EN=0; EN<${#E}; EN++ )); do
          if [ "${E:EN:1}" = '{' ]; then T=$((T+1)); else T=$((T-1)); [ "$T" -ge 0 ] || reviewer_read_deny; fi
        done
        [ "$T" -eq 0 ] || reviewer_read_deny
        RV_X=(); RV_CALLS=0
        rv_expand "$RV" || reviewer_read_deny
        for E in "${RV_X[@]}"; do
          T=${E//\[/}; T=${T//\]/}   # [.][.] is .. in a glob
          case "/$T/" in */../*) reviewer_read_deny ;; esac
          EN=$(rv_norm "$E"); LEX=1
          case $EN in
            '~'*) reviewer_read_deny ;;
            /*) rv_under "$EN" "$PWD" "$PHYS" "$CPDR" || LEX=0 ;;   # outside by its text: only an existing path that resolves (symlinks, /var -> /private/var) to the project is let through below
          esac
          # an existing path (for a pattern: the literal folder before its first glob character) must stay inside the project once symlinks are followed
          case $EN in
            *[*?[]*) T=${EN%%[*?[]*}; case $T in */*) T=${T%/*} ;; *) T= ;; esac ;;
            *) T=$EN ;;
          esac
          PP=
          [ -z "$T" ] || PP=$(rv_phys "$T")
          case $PP in
            '') [ "$LEX" -eq 1 ] || reviewer_read_deny ;;
            LOOP) reviewer_read_deny ;;
            *) rv_under "$PP" "$PHYS" "$CPHYS" || reviewer_read_deny ;;
          esac
        done
      }
      while IFS= read -r -d '' RV || [ -n "$RV" ]; do rv_check "$RV"; done < <(printf '%s' "$INPUT" | jq -j "$RFILT"' | .[] | (., "\u0000")' 2>/dev/null)
    fi ;;
  Bash)
    C=$(printf '%s' "$INPUT" | jq -er '.tool_input.command | select(type == "string")') \
      || { echo "Blocked: hook input has no readable command, so the review-marker guard cannot check it." >&2; exit 2; }
    # The code-reviewer has no shell (2.24.0): any Bash call from it is refused, whatever the command says.
    is_reviewer && { echo "Blocked: the code-reviewer has no shell. Read .claude/review-input/ (scripts/prepare-review.sh writes it), report the findings and end with the REVIEW-VERDICT line; the author agent runs commands and changes the code." >&2; kit_event guard.review-marker block "the code-reviewer has no shell"; exit 2; }
    CL=$(printf '%s' "$C" | tr '[:upper:]' '[:lower:]')
    # A quoted piece can hide a verb (`t'ee'`, `git 'merge'`, `m"v"`), so every rule below also looks at a copy with the QUOTE CHARACTERS removed
    # (their contents kept) at COMMAND positions: the start of a segment (after ; & | or a newline, past env/sudo/xargs/VAR=x wrappers) or right after
    # `git`. Looking only at command positions keeps a quoted word that is just data (`git commit -m "merge fix"`, `grep "mv target"`) from tripping them.
    SEGSTART='(^|[;&|(){`!]|(^|[[:space:]])(then|else|elif|do|if|while|until))[[:space:]]*(([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|([^[:space:]]*/)?(env|command|sudo|xargs|time|nohup|exec|nice|timeout|stdbuf|caffeinate|noglob|coproc|eval|builtin))[[:space:]]+(-[^[:space:]]+[[:space:]]+([^-[:space:]][^[:space:]]*[[:space:]]+)?)*([0-9][0-9.]*[smhd]?[[:space:]]+)?)*'
    # `git`, optionally path-qualified, then global options: -C dir (a directory with spaces once quotes are gone), -c k=v,
    # --git-dir/--work-tree/--namespace/--exec-path/--config-env with a value, any other dash word without one (2.23.4)
    GITG='([^[:space:]]*/)?git([[:space:]]+(-[Cc][[:space:]]+[^-[:space:]][^[:space:]]*|-C[[:space:]]+[^[:space:]]*/[^[:space:]]*([[:space:]]+[^-[:space:]/][^[:space:]/]*)*|--(git-dir|work-tree|namespace|exec-path|config-env|super-prefix|attr-source)[[:space:]]+[^-[:space:]][^[:space:]]*|-[^[:space:]]+))*'
    WRITE_AT_VERB="${SEGSTART}([^[:space:]]*/)?(tee|mv|cp|rm|chmod|truncate|ln|dd|patch|install|touch|ditto|rsync|sponge|python[0-9.]*|perl|ruby|node|php|awk|gawk|xxd|tar|ex|vi|vim|openssl|base64|wget)([[:space:]]|\$)|${SEGSTART}([^[:space:]]*/)?(sh|bash[0-9.-]*|rbash|zsh|dash|ksh|mksh|csh|tcsh|fish|yash)[[:space:]]+(([-+][A-Za-z]*[oO][[:space:]]+[A-Za-z_]+|--(rcfile|init-file)[[:space:]]+[^[:space:]]+|[-+][^[:space:]]*)[[:space:]]+)*-[A-Za-z]*c[A-Za-z]*([[:space:]]|\$)|${SEGSTART}${GITG}[[:space:]]+archive([[:space:]]|\$)|${SEGSTART}sort[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o([[:space:]]|\$)|${SEGSTART}curl[[:space:]]+([^|;&]*[[:space:]])?-([A-Za-z]*o|-output)|${SEGSTART}${GITG}[[:space:]]+[^|;&]*[[:space:]]--(o=|ou[a-z-]*([=[:space:]]|\$))|${SEGSTART}${GITG}[[:space:]]+(checkout|restore|rm|apply|stash|reset)([^A-Za-z0-9_-]|\$)|${SEGSTART}(sed|perl)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i"
    CLB=$CL$'\n'$(norm_cmd "$CL")   # the command text as written and in its normal form (2.29.0 review): a doubled slash or a /./ segment names the same file
    case $CLB in *.review-pass*|*.pr-review-pass*|*.density-pass*|*.mutation-last-run*|*.canary-last-run*|*.slow-pass*|*review-input*|*.review-lanes.d*|*.claude/.readiness*|*dashboard/runs.jsonl*) read_only_cmd "$CL" || deny ;; esac
    case $CL in *record-review*|*record-pr-review*)
      # reading the script (cat, grep, head ...) or a plain `git ...` command that merely names it (git add scripts/record-review.sh) is fine
      read_only_cmd "$CL" || { case $C in *$'\n'*|*$'\r'*) false ;; *) GITRE='^[[:space:]]*git[[:space:]][^;&|$`<>]*$'; [[ $C =~ $GITRE ]] ;; esac; } || deny ;;
    esac
    # Rule 2: a write-like word in a command that names a gate file. Reads (cat, grep, jq .) pass.
    # `2>&1` and `>/dev/null` are not writes to the gate file.
    CW=$(printf '%s' "$C" | sed -E 's/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>&[0-9]([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g; s/(^|[[:space:]])[0-9]?>>?[[:space:]]*\/dev\/null([;|&)]|[[:space:]]|$)/ \2/g')
    # Words inside quotes are data (a --class "patch level mismatch" argument), not write commands;
    # a gate PATH is still looked for in CW, quotes and all.
    CWQ=$(printf '%s' "$CW" | sed -E "s/\"[^\"]*\"//g; s/'[^']*'//g")
    CWD=$(printf '%s' "$CW" | sed -E "s/[\$]([\"'])/\\1/g" | tr -d "\"'\\\\")
    GATE_IN_CMD='(\.claude/(settings(\.local)?\.json|approval-prompts\.off|model-pins\.floor|agents/([^/ ]+/)*[^/ ]+\.md|ci-checks\.d/[^/ ]+|(test|lint|format|audit|security|sast|iac|supply-chain|containers|trufflehog|gitleaks|coverage|mutation|skipped-tests|kit-verify)-command|coverage-floor|audit-cadence|audit-cadence-required|pr-template-required|audit-accepted|mutation-max-age-days|max-file-lines|size-allow|focused-tests\.allow|commit-msg-pattern|\.kit-(decisions|enabled-checks|installed-hashes)|kit-local-owned|security-paths|semgrep-config|semgrep-packs|dast-url|dast-strict|dast-openapi|dast-active|nuclei-severity|nuclei-image|headers-url|required-headers|owasp-lists|review-lanes|readiness-na|web-surface|agent-memory[a-z-]*/code-reviewer|dependency-notes\.md|licence-allow|install-scripts\.allow|allowed-registries|pii-allow|sri-allow|trivy-image|canary/[^/ ]+|canary-results\.jsonl|protected-branches|require-slow-pass|diff-tests\.allow|diff-tests-min-lines|infra-gate\.patterns|infra-gate\.plan-required\.patterns|ratchet-waivers\.md|secret-files\.allow|release-pattern|defects\.jsonl|defect-density\.config\.json|density-history\.jsonl|\.trend-audit-override-[0-9a-f]+)|\.husky/(pre-commit|post-commit|pre-push|commit-msg)|scripts/(require-review|require-push-approval|require-merge-approval|require-infra-approval|git-scope|guard-review-marker|record-review|record-pr-review|prepare-review|pr-head|verify-review-proof|ci-local|check-model-pins|detect-test-command|check-diff-size|require-release-density|require-trend-audit|defect-density|density-trend-audit|count-kloc|lint-and-test|log-defect|init-defect-density-baseline|pr-open|pr-diff|detect-provider|track-merge-for-audit|check-secret-files|check-ratchets|check-focused-tests|check-file-size|check-commit-msg|check-security-patterns|security-sensitive|check-secrets-staged|check-pii|check-diff-tests|check-sri|check-new-dependencies|check-audit-freshness|check-pr-template|check-allowlist-expiry|kit-run-record)\.sh|\.git/(config|hooks/[^/ ]+)|\.gitleaks\.toml|\.gitleaksignore|\.trivyignore|osv-scanner\.toml|\.semgrep/[^/ ]+|stryker(\.[a-z0-9_-]+)*\.conf(ig)?\.(json|js|mjs|cjs))'
    WRITE_WORD='(>|--o[a-z-]*=|--ou[a-z-]*([[:space:]]|$)|\btee\b|sed[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i|perl[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*i|\b(mv|cp|rm|chmod|truncate|ln|dd|patch|ditto|rsync)\b|(^|[[:space:];|&(/])(install|touch|sponge|python[0-9.]*|perl|ruby|node|php|awk|gawk|xxd|tar|ex|vi|vim)([[:space:]]|$)|(^|[[:space:];|&(/])(sh|bash|zsh|dash|ksh)[[:space:]]+(-[A-Za-z]+[[:space:]]+)*-[A-Za-z]*c([[:space:]]|$)|curl[[:space:]]+([^|;&]*[[:space:]])?-([A-Za-z]*o|-output)|sort[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o\b|uniq[[:space:]]+[^|;&[:space:]]+[[:space:]]+[^|;&[:space:]]+|wget[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o|base64[[:space:]]+([^|;&]*[[:space:]])?-[A-Za-z]*o\b|openssl[[:space:]]+[^|;&]*-out|git[[:space:]]+archive|git[[:space:]]+(checkout|restore|rm|apply|stash|reset))'
    # An agent file whose name holds a space can only be written quoted or backslash-escaped (2.29.1): read such words as the shell would, with the spaces
    # inside them turned into _, so the agent-file part of the pattern sees one name. Quoting is followed within a line only.
    CWS=
    case $CL in *agents*) CWS=$(printf '%s' "$CW" | LC_ALL=C awk '{ q = ""; n = length($0)
      for (i = 1; i <= n; i++) { c = substr($0, i, 1)
        if (c == "\\" && q != "\047") { c = substr($0, ++i, 1) }
        else if (q != "") { if (c == q) { q = ""; continue } }
        else if (c == "\"" || c == "\047") { q = c; continue }
        else { printf "%s", c; continue }
        printf "%s", (c == " " || c == "\t") ? "_" : c }
      print "" }') ;; esac
    if { printf '%s' "$CW" | grep -qiE "$GATE_IN_CMD" || printf '%s' "$CWD" | grep -qiE "$GATE_IN_CMD" || norm_cmd "$CW" | grep -qiE "$GATE_IN_CMD" \
         || norm_cmd "$CWS" | grep -qiE '\.claude/agents/([^/ ]+/)*[^/ ]+\.md'; } \
       && { printf '%s' "$CWQ" | grep -qiE "$WRITE_WORD" || printf '%s' "$CWD" | grep -qiE "$WRITE_AT_VERB"; }; then
      ask "a Bash command that writes to a gate file"
    fi
    # Rule 2b: pointing git at a different hooks directory, or aliasing a git command, switches the
    # gates off without touching any gate file. Reads (`git config core.hooksPath`) pass.
    if printf '%s' "$CW" | grep -qiE 'git[[:space:]]+config[[:space:]]+([^|;&]*[[:space:]])?(core\.hooksPath|alias\.[A-Za-z0-9_.-]+)[[:space:]]+[^[:space:]]|git[[:space:]]+config[[:space:]]+--unset(-all)?[[:space:]]+(core\.hooksPath|alias\.)'; then
      ask "a Bash command that changes git's hooks path or aliases"
    fi
    # Rule 4 (inverted in 2.23.0): ANY command that names an approval marker asks the user, unless it is a tiny read-only shape
    # (read_only_cmd) or one of the fixed whole-command shapes of carrier_shape (a plain commit / PR / issue message, a plain rm of markers). This replaces a list of
    # write verbs, which every new tool (python -c, awk, sort -o, sponge, openssl, curl -o ...) stepped around. The marker's basename
    # is matched anywhere, so `cd .claude && echo x > .push-approved` is caught as well. A name BUILT by the shell (a glob, a variable,
    # brace expansion) is not seen: this prompt is a forcing function, not a boundary.
    APPROVAL_NAME='\.(push-approved|merge-approved-[A-Za-z0-9._-]+|infra-approved-[A-Za-z0-9._-]+|infra-plan-reviewed-[A-Za-z0-9._-]+)'
    if { printf '%s' "$CW" | grep -qiE "$APPROVAL_NAME" || printf '%s' "$CWD" | grep -qiE "$APPROVAL_NAME"; } && ! read_only_cmd "$CL"; then
      CARRIER=0
      carrier_shape "$C" && CARRIER=1
      if [ "$CARRIER" = 0 ]; then
        M=$(printf '%s' "$CW" | grep -Eoi "$APPROVAL_NAME" | head -1); [ -n "$M" ] || M=$(printf '%s' "$CWD" | grep -Eoi "$APPROVAL_NAME" | head -1)
        M=$(printf '%s' "$M" | tr '[:upper:]' '[:lower:]')
        case $M in .push-approved*) FAM=push ;; .merge-approved-*) FAM=merge ;; *) FAM=infra ;; esac
        approval_ask "$FAM" "a Bash command that names $M and is not a plain read"
      fi
    fi
    # Rule 2c: commands that create commits WITHOUT going through `git commit` (so no review gate and no
    # pre-commit hook run for them): merge, cherry-pick, rebase, commit-tree, am, revert and a plain pull.
    # They stay possible, but Claude Code asks the user first. Fast-forward-only forms and --abort/--quit/--skip are not asked.
    # Each ;/&/| segment is judged on its own: the exclusion flags must be in the SAME segment as the subcommand
    # (`git merge foo; git rebase --abort` still asks), and a quoted subcommand (`git 'merge' foo`) is seen.
    SUB_OLD='git[[:space:]]+([^|;&]*[[:space:]])?(merge|cherry-pick|rebase|commit-tree|am|revert|pull)([[:space:]]|$)'
    SUB_NEW='(^|[[:space:]])git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(merge|cherry-pick|rebase|commit-tree|am|revert|pull)([[:space:]]|$)'
    EXCL_2C='--(ff-only|abort|quit|skip)([[:space:]]|$)'
    ASK_2C=""
    if [ "${#C}" -gt 32768 ] && printf '%s' "$CWD" | grep -qiE 'git.*(merge|cherry-pick|rebase|commit-tree|revert|pull)'; then ASK_2C=1; fi
    if [ -z "$ASK_2C" ]; then
      while IFS= read -r SEG; do
        if printf '%s' "$SEG" | grep -qiE "$SUB_OLD" && ! printf '%s' "$SEG" | grep -qiE -e "$EXCL_2C"; then ASK_2C=1; break; fi
      done <<EOS
$(printf '%s\n' "$CWQ" | tr ';&|' '\n\n\n')
EOS
    fi
    if [ -z "$ASK_2C" ]; then
      while IFS= read -r SEG; do
        if printf '%s' "$SEG" | grep -qiE "$SUB_NEW" && ! printf '%s' "$SEG" | grep -qiE -e "$EXCL_2C"; then ASK_2C=1; break; fi
      done <<EOS
$(printf '%s\n' "$CWD" | tr ';&|' '\n\n\n')
EOS
    fi
    if [ -n "$ASK_2C" ]; then
      jq -n '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:"This creates commits without the commit review gate (git merge, cherry-pick, rebase, commit-tree, am, revert or a plain pull skips the pre-commit hook and the review check). Confirm with the user before running it."}}'
      exit 0
    fi ;;
esac
exit 0
