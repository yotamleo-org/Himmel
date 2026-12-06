#!/usr/bin/env bash
# scripts/handover/suite-coverage.sh — Read-only: says, per suite,
# whether CI actually runs it, DERIVED from scripts/ci/run-shell-tests.sh's own
# tables (never hand-copied, so it cannot drift from them).
#
#   suite-coverage.sh [--runner <run-shell-tests.sh>] [--root <repo-root>] <suite-path>...
#
# Verdicts (one line per suite):
#   runs in PR CI (ci-quick claude-startup group)   a SKIP_LIST entry under scripts/testing/: the
#                                              ci-quick claude-startup steps run it on every PR
#   not run in CI (SKIP_LIST) — uncovered      any other SKIP_LIST entry; NEVER write "CI verifies"
#   superseded by <wrappers>                   SKIP_LIST entry whose reason names its --only wrappers,
#                                              each existing under --root and not in SKIP_LIST; else
#                                              the monolith is reported uncovered
#   nightly only (extended tier, cap Ns)       SUITE_TIER_DEFAULT "extended"
#   runs in PR CI (cap Ns)                     everything else
# The cap is read from the runner's _suite_timeout_for case table as data (Linux
# caps); the runner's shell is never executed.
# Exit 0 = every suite classified, 2 = usage / unreadable or unintelligible
# runner, 3 = at least one suite is unknown (printed as such).
set -uo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
runner="$HERE/../ci/run-shell-tests.sh"
default_runner=1
root="$HERE/../.."
suites=()
while [ $# -gt 0 ]; do
  case "$1" in
    --runner) [ $# -ge 2 ] || break; runner="$2"; default_runner=0; shift 2 ;;
    --root) [ $# -ge 2 ] || break; root="$2"; shift 2 ;;
    *) suites+=("$1"); shift ;;
  esac
done
if [ $# -gt 0 ] || [ ! -r "$runner" ] || [ "${#suites[@]}" -eq 0 ]; then
  echo "usage: suite-coverage.sh [--runner <run-shell-tests.sh>] [--root <repo-root>] <suite-path>..." >&2
  exit 2
fi

table() { awk -v v="$1" '$0 == v "=\"" {on=1; next} on && $0 == "\"" {closed=1; exit} on; END {exit on && !closed}' "$runner"; }
if ! skip_list="$(table SKIP_LIST)" || ! tier_list="$(table SUITE_TIER_DEFAULT)"; then
  echo "suite-coverage.sh: $runner has an unterminated SKIP_LIST / SUITE_TIER_DEFAULT table — not a run-shell-tests.sh this helper understands" >&2
  exit 2
fi

if [ -z "$skip_list" ] || [ -z "$tier_list" ]; then
  echo "suite-coverage.sh: $runner has no SKIP_LIST / SUITE_TIER_DEFAULT table — not a run-shell-tests.sh this helper understands" >&2
  exit 2
fi

cap_arms="$(awk '
  function fail(m) { print "!ERR\t" NR ": " m; bad = 1; exit }
  function done_arm(v) { print pat "\t" v; if (pat == "*") star = 1; arm = 0 }
  /^_suite_timeout_for\(\) \{/ { fn = 1; next }
  !on && fn && /^  case "\$\{1#\.\/\}" in$/ { on = 1; next }
  !on { next }
  /^  esac$/ { if (arm) fail("an arm is missing its body"); closed = 1; exit }
  /^[ \t]*$/ { next }
  /^[ \t]*#/ { next }
  /^    [][A-Za-z0-9_.\/*?|-]+\)$/ {
    if (arm) fail("an arm is missing its body")
    pat = $0; sub(/^    /, "", pat); sub(/\)$/, "", pat); arm = 1
    na = split(pat, q, "|")
    for (i = 1; i <= na; i++) if (q[i] == "" || pat ~ /\|$/) fail("empty alternative in the pattern list: " pat)
    next
  }
  { b = $0; sub(/ ;;[ \t]*#.*$/, " ;;", b) }
  arm && b ~ /^      printf \047[0-9]+\047 ;;$/ { v = b; sub(/^      printf \047/, "", v); sub(/\047.*$/, "", v); done_arm(v + 0); next }
  arm && b == "      printf \047%s\047 \"$SUITE_TIMEOUT\" ;;" {
    if (pat != "*") fail("only the * arm may answer the default")
    done_arm("D"); next
  }
  arm && b ~ /^      if [^;]*; then printf \047[0-9]+\047; else printf \047[0-9]+\047; fi ;;$/ {
    cond = b; sub(/^      if /, "", cond); sub(/; then printf .*$/, "", cond)
    tail = b; sub(/^.*; then printf \047/, "", tail); split(tail, p, "\047")
    nt = split(cond, t, / \|\| /); hit = 0
    for (i = 1; i <= nt; i++) {
      if (t[i] !~ /^\[ "\$\{[A-Z_][A-Z0-9_]*:-[a-z0-9]*\}" = [a-z0-9]+ \]$/) fail("unsupported condition: " cond)
      d = t[i]; sub(/^.*:-/, "", d); sub(/\}.*$/, "", d)
      l = t[i]; sub(/^.* = /, "", l); sub(/ \]$/, "", l)
      if (d == l) hit = 1
    }
    done_arm((hit ? p[1] : p[3]) + 0); next
  }
  { fail("unrecognised line in the case table: " $0) }
  END { if (bad) exit; if (!closed || !star) { print "!ERR\tno complete case table ending in a * arm"; exit } }
' "$runner")"
# shellcheck disable=SC2016 # a literal pattern for the runner's own source line
default_cap="$(grep -m1 -o '^SUITE_TIMEOUT=\$(_suite_num SUITE_TIMEOUT "\${SUITE_TIMEOUT:-[0-9][0-9]*}" [0-9][0-9]*)$' "$runner" | sed 's/.*:-\([0-9]*\)}.*/\1/')"
if [ -z "$cap_arms" ] || [ -z "$default_cap" ] || [[ "$cap_arms" == *'!ERR'* ]]; then
  why=""; [[ "$cap_arms" == *'!ERR'* ]] && why=" (${cap_arms#*'!ERR'$'\t'})"
  echo "suite-coverage.sh: $runner has no readable _suite_timeout_for case table or SUITE_TIMEOUT default — not a run-shell-tests.sh this helper understands$why" >&2
  exit 2
fi
cap() {
  local line pats n pat rest s="${1#./}"
  REPLY=""
  while IFS= read -r line; do
    pats="${line%%$'\t'*}"; n="${line##*$'\t'}"
    if [ "$pats" = '*' ]; then
      if [ "$n" = D ]; then REPLY="$default_cap"; else REPLY="$n"; fi
      return 0
    fi
    rest="$pats|"
    while [ -n "$rest" ]; do
      pat="${rest%%|*}"; rest="${rest#*|}"
      # shellcheck disable=SC2053 # $pat is a glob on purpose; [[ == ]] matches it without evaluating anything
      if [[ "$s" == $pat ]]; then
        case "$n" in ''|*[!0-9]*) return 1 ;; esac
        REPLY="$n"; return 0
      fi
    done
  done <<< "$cap_arms"
  return 1
}

entry_for() {
  local line path
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    read -r path _ <<< "${line%%#*}"
    case "$2" in "$path"|*"/$path") REPLY="$line"; return 0 ;; esac
  done <<< "$1"
  REPLY=""
  return 1
}

case "$runner" in */*) runner_dir="${runner%/*}" ;; *) runner_dir="." ;; esac
tsv_rows=""
if [ -r "$runner_dir/suite-reasons.tsv" ]; then
  while IFS= read -r line || [ -n "$line" ]; do tsv_rows="$tsv_rows$line"$'\n'; done < "$runner_dir/suite-reasons.tsv"
fi
tsv_skip_reason() {
  local line rest
  REPLY=""
  while IFS= read -r line; do
    [ "${line%%$'\t'*}" = skip ] || continue
    case "$line" in *$'\t'*) rest="${line#*$'\t'}" ;; *) continue ;; esac
    [ "${rest%%$'\t'*}" = "$1" ] || continue
    case "$rest" in *$'\t'*) rest="${rest#*$'\t'}"; REPLY="${rest%%$'\t'*}" ;; esac
    return 0
  done <<< "$tsv_rows"
  return 1
}

wrapper_re='test-[A-Za-z0-9._-]*\.sh'
rc=0
for s in "${suites[@]}"; do
  s="${s#./}"
  if entry_for "$skip_list" "$s"; then
    line="$REPLY"
    reason="${line#*#}"
    read -r entry_path _ <<< "${line%%#*}"
    if tsv_skip_reason "$entry_path"; then
      reason=" $REPLY"
    fi
    if [[ "$entry_path" == scripts/testing/* ]]; then
      echo "$s: runs in PR CI (ci-quick claude-startup group)"
    elif [[ "$reason" == *'superseded by'* ]]; then
      case "$s" in */*) wdir="${s%/*}" ;; *) wdir="." ;; esac
      wrappers=""; seen=$'\n'; rest="$reason"
      while [[ "$rest" =~ $wrapper_re ]]; do
        w="${BASH_REMATCH[0]}"; rest="${rest#*"$w"}"
        [ "$w" = "${s##*/}" ] && continue
        case "$seen" in *$'\n'"$w"$'\n'*) continue ;; esac
        seen="$seen$w"$'\n'; wrappers="${wrappers:+$wrappers, }$w"
      done
      lost=""
      while IFS= read -r w; do
        [ -n "$w" ] || continue
        wp="$wdir/$w"
        if [ ! -f "$root/$wp" ]; then lost="${lost:+$lost, }$w (missing)"
        elif entry_for "$skip_list" "$wp"; then lost="${lost:+$lost, }$w (in SKIP_LIST)"; fi
      done <<< "$seen"
      if [ -z "$wrappers" ]; then
        echo "$s: not run in CI (SKIP_LIST) — uncovered; its reason names no wrapper, so none can be confirmed — never write \"CI verifies\" for it"
      elif [ -n "$lost" ]; then
        echo "$s: not run in CI (SKIP_LIST) — uncovered; superseded by wrappers that do not carry it: $lost — never write \"CI verifies\" for it"
      else
        echo "$s: superseded by $wrappers (monolith in SKIP_LIST; the wrappers carry the coverage)"
      fi
    else
      echo "$s: not run in CI (SKIP_LIST) — uncovered; never write \"CI verifies\" for it —${reason}"
    fi
  elif [ "$default_runner" -eq 1 ] && { [ ! -f "$root/$s" ] || [[ "${s##*/}" != test-*.sh ]]; }; then
    echo "$s: unknown — not an existing test-*.sh suite in this repo; coverage cannot be stated"
    rc=3
  else
    cap "$s"; c="$REPLY"
    case "$c" in ''|*[!0-9]*) echo "suite-coverage.sh: could not evaluate the runner's cap for $s" >&2; exit 2 ;; esac
    tier=""
    if entry_for "$tier_list" "$s"; then read -r _ tier _ <<< "$REPLY"; fi
    if [ "$tier" = extended ]; then
      echo "$s: nightly only (extended tier, cap ${c}s) — not in per-PR CI"
    else
      echo "$s: runs in PR CI (cap ${c}s)"
    fi
  fi
done
exit "$rc"
