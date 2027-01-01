#!/usr/bin/env bash
# triviality-gate - deterministic CR triviality classifier.
# Reads ONE unified diff on stdin, prints exactly one verdict line to stdout
# ('trivial' or 'nontrivial'), one short reason line to stderr, and exits 0 on
# any verdict (exit 2 only on usage error). WIRED into critic-panel.sh (a
# trivial verdict strips the paid tier); the CLI form remains standalone.
#
set -euo pipefail

path_is_safety() {
  case "$1" in
    scripts/hooks/*|scripts/guardrails/*|.claude/*|.github/*) return 0 ;;
    scripts/cr/*|scripts/hermes/*|scripts/lanes/*) return 0 ;;
    scripts/handover/cr-scores.sh|scripts/handover/cr-tune.sh|scripts/handover/coderabbit-count.mjs|scripts/handover/standards-cadence.sh|scripts/handover/known-findings.sh|scripts/handover/known-findings.json|scripts/handover/critics.json|scripts/handover/perspectives/evidence-claim.md|scripts/handover/perspectives/outside-security.md|scripts/handover/install-cr-gate.sh|scripts/handover/set-impl-family.sh|scripts/handover/blast-scope.cjs|scripts/handover/critic-pair.cjs|scripts/handover/single-family.sh|scripts/handover/claude-floor.mjs) return 0 ;;
  esac
  case "${1##*/}" in
    CLAUDE.md|AGENTS.md|llms.txt|.pre-commit-config.yaml|backends.json) return 0 ;;
  esac
  return 1
}

path_is_doc() {
  case "$1" in
    docs/*) return 0 ;;
    *.md|*.markdown|*.txt) return 0 ;;
  esac
  case "${1##*/}" in
    LICENSE*) return 0 ;;
  esac
  return 1
}

triviality_patterns() {
  local root base list=scripts/ci/ci-trust-paths.txt entry
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || return 1
  # shellcheck disable=SC1091
  [ -r "$root/lib/review-default-base.sh" ] && . "$root/lib/review-default-base.sh" || return 1
  # shellcheck disable=SC1091
  [ -r "$root/lib/git-clean.sh" ] && . "$root/lib/git-clean.sh" || return 1
  git_env_scrub
  base=$(cr_default_base_ref) || return 1
  entry=$(git ls-tree --full-tree "$base" -- "$list") || return 1
  if [ -n "$entry" ]; then
    git show "$base:$list" | grep -Ev '^[[:space:]]*(#|$)'
  else
    grep -Ev '^[[:space:]]*(#|$)' "$root/ci/ci-trust-paths-core.txt"
  fi
}

classify_triviality() {
  local diff_text="$1"
  local override="${CR_TRIVIALITY_OVERRIDE:-}"
  local line rest apath bpath path paths="" patterns rc
  local tests=1 deleted=0 net=0 hunk=0
  local nfiles=0 nlines=0 any_safety=0 all_docs=1

  if [ -n "$override" ]; then
    case "$override" in
      full)    printf 'nontrivial\toverride\n'; return 0 ;;
      trivial) ;;
      *)
        echo "triviality-gate: unknown CR_TRIVIALITY_OVERRIDE='$override', ignoring" >&2
        override=""
        ;;
    esac
  fi

  if [ -z "$diff_text" ]; then
    printf 'nontrivial\tempty-diff fail-closed\n'; return 0
  fi

  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in
      "diff --git"*)
        nfiles=$((nfiles + 1))
        hunk=0
        rest="${line#diff --git a/}"
        apath="${rest%% b/*}"
        bpath="${rest#* b/}"
        if [[ "$line" == *'"'* || "$rest" = "$line" || "$rest" = "$apath" ||
              -z "$apath" || -z "$bpath" || "$bpath" == *" b/"* ]]; then
          printf 'nontrivial\tunparseable-header\n'; return 0
        fi
        for path in "$apath" "$bpath"; do
          paths+="$path"$'\n'
          if path_is_safety "$path"; then any_safety=1; fi
          if ! path_is_doc "$path"; then all_docs=0; fi
          case "${path##*/}" in
            test-*.sh|*.test.mjs|*.test.cjs|*.test.js|*.test.ts) ;;
            *) tests=0 ;;
          esac
        done
        ;;
      "deleted file mode "*) deleted=1 ;;
      "@@"*) hunk=1 ;;
      [-+]*)
        if [ "$hunk" = 0 ]; then
          case "$line" in
            "+++ /dev/null") deleted=1; continue ;;
            "--- a/"*|"+++ b/"*|"--- /dev/null") continue ;;
          esac
        fi
        nlines=$((nlines + 1))
        case "$line" in +*) net=$((net+1)) ;; *) net=$((net-1)) ;; esac
        ;;
    esac
  done < <(printf '%s\n' "$diff_text")

  if [ "$nfiles" -eq 0 ]; then
    printf 'nontrivial\tno-paths fail-closed\n'; return 0
  fi

  if [ "$any_safety" -eq 1 ]; then
    printf 'nontrivial\tsafety-path\n'; return 0
  fi
  rc=0
  if patterns=$(triviality_patterns); then
    printf '%s' "$paths" | grep -E -f <(printf '%s\n' "$patterns") >/dev/null || rc=$?
    if [ "$rc" = 0 ]; then printf 'nontrivial\ttrust-path\n'; return 0; fi
  fi
  if [ "$rc" != 1 ]; then printf 'nontrivial\ttrust-list-unreadable\n'; return 0; fi
  if [ "$override" = "trivial" ]; then
    printf 'trivial\toverride\n'; return 0
  fi
  if [ "$all_docs" -eq 1 ]; then
    printf 'trivial\tdocs-only\n'; return 0
  fi
  if [ "$tests" = 1 ] && { [ "$deleted" = 1 ] || [ "$net" -lt 0 ]; }; then
    printf 'nontrivial\ttest-shrink\n'; return 0
  fi
  if [ "$nfiles" -le 1 ] && [ "$nlines" -le 2 ]; then
    printf 'trivial\tone-liner\n'; return 0
  fi
  if [ "$tests" = 1 ] && [ "$nlines" -le 40 ]; then
    printf 'trivial\ttest-only\n'; return 0
  fi
  printf 'nontrivial\tsubstantive\n'
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  [ $# -eq 0 ] || { echo "usage: triviality-gate.sh < unified-diff" >&2; exit 2; }
  diff_input="$(cat)"
  result="$(classify_triviality "$diff_input")"
  printf '%s\n' "${result%%$'\t'*}"
  printf '%s\n' "${result#*$'\t'}" >&2
  exit 0
fi
