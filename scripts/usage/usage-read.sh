#!/usr/bin/env bash
# scripts/usage/usage-read.sh -- read CLI for the per-ticket usage store
# Consumers use this instead of touching transcript JSONL. Usage: [--store <dir>] [--ticket KEY] [--all] | [--store <dir>] --phase-cost [--day YYYY-MM-DD] [--all]. Prints JSONL: the LATEST record per ticket (--all: every version in append order; rows without a ticket are skipped); --phase-cost prints the LATEST phase-cost row per (day, session, phase) instead (with --all, every stored version in append order) and does not combine with --ticket. Schema: docs/internals/usage-records.md.
# Platform guard: bash 3.2-safe + jq.
set -euo pipefail

STORE="${HIMMEL_USAGE_STORE:-${HOME}/.himmel/state/usage}"
ARGS=("$@")
TICKET=""
ALL=0
PC=0
DAY=""
FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --store)  STORE="${2:-}"; shift 2 ;;
    --file)   FILE="${2:-}"; shift 2 ;;
    --ticket) TICKET="${2:-}"; shift 2 ;;
    --all)    ALL=1; shift ;;
    --phase-cost) PC=1; shift ;;
    --day)    DAY="${2:-}"; shift 2 ;;
    *) echo "usage-read: unknown argument: $1" >&2; exit 1 ;;
  esac
done
[ "$PC" = 1 ] || [ -z "$DAY" ] || { echo "usage-read: --day needs --phase-cost" >&2; exit 1; }
[ "$PC" = 0 ] || [ -z "$TICKET" ] || { echo "usage-read: --ticket does not combine with --phase-cost" >&2; exit 1; }

[ -n "$FILE" ] || FILE="$STORE/records.jsonl"
[ -f "$FILE" ] || { echo "usage-read: no store at $FILE" >&2; exit 1; }

canon_path() {
  local p="$1" n=0 t d
  while [ -L "$p" ]; do
    n=$((n + 1)); [ "$n" -le 40 ] || return 1
    t="$(readlink "$p")" || return 1
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
  done
  [ "$n" -eq 0 ] || [ -e "$p" ] || return 1
  d="$(cd "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$d" "$(basename "$p")"
}
CANON_FILE="$(canon_path "$FILE")" || { echo "usage-read: $FILE is a dangling or looping symlink" >&2; exit 1; }
CANON_DIR="$(dirname "$CANON_FILE")"

archived() {
  [ -e "$CANON_FILE.manifest.json" ] || [ -e "$CANON_FILE.journal.json" ] || compgen -G "$CANON_FILE.*.jsonl.zst" >/dev/null
}

if archived; then
  [ -w "$CANON_DIR" ] || { echo "usage-read: $CANON_DIR holds archive generations and is not writable; the logical stream needs the writer fence" >&2; exit 1; }
  HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=../lib/resolve-node.sh
  . "$HERE/../lib/resolve-node.sh" || exit 1
  NODE="$(resolve_node)" || { echo "usage-read: node is required to read archive generations" >&2; exit 1; }
  # shellcheck source=../lib/prim.sh
  . "$HERE/../lib/prim.sh" || exit 1
  WORK="$(tmpdir)" || exit 1
  SNAP="$WORK/records.jsonl"; trap 'rm -rf "$WORK"' EXIT; trap 'exit 130' INT TERM HUP
  { mkdir "$WORK/ustore" && ln -s "$CANON_FILE" "$WORK/ustore/records.jsonl"; } || { echo "usage-read: cannot stage the store link" >&2; exit 1; }
  n=0
  until HIMMEL_USAGE_STORE="$WORK/ustore" "$NODE" "$HERE/../observability/compact-ledgers.mjs" \
      --registry "${HIMMEL_LEDGER_REGISTRY:-$HERE/../observability/ledgers.json}" --id usage-records --read > "$SNAP" 2> "$SNAP.err"; do
    n=$((n + 1))
    if ! grep -q 'ledger lock busy' "$SNAP.err" || [ "$n" -ge 120 ]; then
      echo "usage-read: archive-aware read failed: $(cat "$SNAP.err")" >&2; exit 1
    fi
    sleep 0.5
  done
  FILE="$SNAP"
elif [ ! -w "$CANON_DIR" ]; then
  SNAP="$(mktemp)"; trap 'rm -f "$SNAP"' EXIT; trap 'exit 130' INT TERM HUP
  cat "$FILE" > "$SNAP"
  [ -z "$(tail -c1 "$SNAP")" ] || { echo "usage-read: $FILE ends mid-line (writer active on a store this reader cannot lock); retry" >&2; exit 1; }
  FILE="$SNAP"
else
  LOCK="$CANON_DIR/.lock"; n=0
  # prim-ok: share usage-compute's directory lock and PID claim; preserve the 60-second deadline.
  until mkdir "$LOCK" 2>/dev/null && ( set -C; : > "$LOCK/pid" ) 2>/dev/null; do
    n=$((n + 1)); [ "$n" -lt 120 ] || { echo "usage-read: store locked: $LOCK (remove it if no run is active)" >&2; exit 1; }
    sleep 0.5
  done
  release_store_lock() {
    trap '' INT TERM HUP
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null || true
  }
  trap release_store_lock EXIT
  trap 'exit 130' INT TERM HUP
  printf '%s\n' "$$" >| "$LOCK/pid" || { echo "usage-read: cannot write the lock owner for $LOCK" >&2; exit 1; }
  if archived; then
    release_store_lock
    trap - EXIT INT TERM HUP
    exec bash "${BASH_SOURCE[0]}" ${ARGS[@]+"${ARGS[@]}"}
  fi
fi

# shellcheck disable=SC2016  # jq's own $vars
jq -c --arg t "$TICKET" --arg d "$DAY" --argjson all "$ALL" --argjson pc "$PC" -n '
  if $pc == 1 then
    [inputs | select(.kind == "phase-cost") | select($d == "" or .day == $d)] as $rows
    | if $all == 1 then $rows[]
      else ($rows | reduce .[] as $r ({}; .["\($r.day)|\($r.session)|\($r.phase)|\($r.account // "unknown")"] = $r) | to_entries | sort_by(.key)[] | .value) end
  else
    [inputs | select(.ticket != null) | select($t == "" or .ticket == $t)] as $rows
    | if $all == 1 then $rows[]
      else ($rows | reduce .[] as $r ({}; .[$r.ticket] = $r) | to_entries | sort_by(.key)[] | .value) end
  end' "$FILE"
