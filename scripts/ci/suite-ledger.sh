#!/usr/bin/env bash
# scripts/ci/suite-ledger.sh — append one row per local suite run to the ledger.

suite_ledger_append() {
  local suite="$1" rc="$2" sec="$3" ledger head station ts esc
  if [ -z "${HIMMEL_SUITE_LEDGER:-}" ]; then
    [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && return 0
    [ "${GITHUB_ACTIONS:-}" = "true" ] && return 0
  fi
  ledger="${HIMMEL_SUITE_LEDGER:-${HOME:-}/.himmel/state/suite-runs.jsonl}"
  case "$rc$sec" in *[!0-9]*|'') return 0 ;; esac
  {
    case "$ledger" in */*) mkdir -p "${ledger%/*}" || return 0 ;; esac
    head=$(git rev-parse HEAD 2>/dev/null) || head='' # swallow-ok: the ledger must never fail a suite; an empty head is a row without a sha
    station=$(hostname 2>/dev/null) || station='' # swallow-ok: the ledger must never fail a suite; falls back to "unknown" below
    [ -n "$station" ] || station=unknown
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    esc=$(printf '%s' "$suite" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')
    station=$(printf '%s' "$station" | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g')
    printf '{"v":1,"ts":"%s","host":"%s","source":"suite-ledger","kind":"suite-run","suite":"%s","head":"%s","rc":%s,"sec":%s,"station":"%s"}\n' \
      "$ts" "$station" "$esc" "$head" "$rc" "$sec" "$station" >> "$ledger"
  } 2>/dev/null || true
  return 0
}
