#!/usr/bin/env bash
# triviality-gate - deterministic CR triviality classifier.
# Reads ONE unified diff on stdin, prints exactly one verdict line to stdout
# ('trivial' or 'nontrivial'), one short reason line to stderr, and exits 0 on
# any verdict (exit 2 only on usage error). WIRED into critic-panel.sh (a
# trivial verdict strips the paid tier); the CLI form remains standalone.
#
# Decision order: override=full -> fail-closed (empty/pathless) -> safety
# carve-out -> override=trivial -> docs-only -> one-liner -> substantive.
# 'trivial' never beats fail-closed or safety paths (codex-adv).
# Pure function (deterministic from diff text + CR_TRIVIALITY_OVERRIDE) plus a
# CLI form guarded by BASH_SOURCE[0] = $0. Mirrors scripts/cr/lane-classify.sh.
# bash 3.2-safe (no mapfile, no associative arrays); ASCII only.
set -euo pipefail

path_is_safety() {
  case "$1" in
    scripts/hooks/*|scripts/guardrails/*|.claude/*|.github/*) return 0 ;;
    scripts/cr/*|scripts/hermes/*|scripts/lanes/*) return 0 ;;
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

classify_triviality() {
  local diff_text="$1"
  local override="${CR_TRIVIALITY_OVERRIDE:-}"
  local line rest apath bpath path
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
      "diff --git "*)
        nfiles=$((nfiles + 1))
        rest="${line#diff --git a/}"
        apath="${rest% b/*}"
        bpath="${rest##* b/}"
        if [ "$bpath" = "dev/null" ]; then
          path="$apath"
        else
          path="$bpath"
        fi
        if path_is_safety "$path"; then any_safety=1; fi
        if ! path_is_doc "$path"; then all_docs=0; fi
        ;;
      [-+]*)
        case "$line" in
          "--- a/"*|"+++ b/"*|"--- /dev/null"|"+++ /dev/null") ;;
          *) nlines=$((nlines + 1)) ;;
        esac
        ;;
    esac
  done < <(printf '%s\n' "$diff_text")

  if [ "$nfiles" -eq 0 ]; then
    printf 'nontrivial\tno-paths fail-closed\n'; return 0
  fi

  if [ "$any_safety" -eq 1 ]; then
    printf 'nontrivial\tsafety-path\n'; return 0
  fi
  if [ "$override" = "trivial" ]; then
    printf 'trivial\toverride\n'; return 0
  fi
  if [ "$all_docs" -eq 1 ]; then
    printf 'trivial\tdocs-only\n'; return 0
  fi
  if [ "$nfiles" -le 1 ] && [ "$nlines" -le 2 ]; then
    printf 'trivial\tone-liner\n'; return 0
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
