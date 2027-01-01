#!/usr/bin/env bash
# billed-exempt: operator-run single measured call, its whole purpose; never scheduled
# operator-run, ONE measured Haiku call through claude-api.sh, to show
# which balance a print-mode call under a linked-org API key draws from.
# The key never passes through argv, a log or a model context: this script reads
# it itself and hands it only to the launcher's environment.
#
# Usage: measure-credit.sh <A|B> <key-id> <key-source> <remaining-usd-before> <read-at>
#   key-source: an op:// reference (read with `op read`) or a private env file
#               holding one ANTHROPIC_API_KEY=<key> line (never sourced).
#   remaining-usd-before: the Console's Promotional credits figure, shown at read-at (a time with its zone);
#               it refreshes the account's snapshot (the gate refuses one older than 600s).
# Prints only the launcher's verdict, the run's outcome fields and its cost.
set -u
set +x
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[ "$#" -eq 5 ] || { echo "usage: measure-credit.sh <A|B> <key-id> <key-source> <remaining-usd-before> <read-at>" >&2; exit 2; }
ACCOUNT="$1" KEY_ID="$2" SOURCE="$3" BEFORE="$4" READ_AT="$5"
case "$BEFORE" in ""|*[!0-9.]*) echo "measure-credit: remaining-usd must be a plain decimal" >&2; exit 2 ;; esac

case "$SOURCE" in
  op://*) KEY="$(op read "$SOURCE")" || { echo "measure-credit: op read failed" >&2; exit 2; } ;;
  *) [ -f "$SOURCE" ] || { echo "measure-credit: key source is neither op:// nor a file" >&2; exit 2; }
     KEY="$(sed -n 's/^ANTHROPIC_API_KEY=//p' "$SOURCE" | head -n 1)" ;;
esac
MODEL="$(bash "$REPO/scripts/lib/supported-models.sh" resolve --model haiku)" || exit 2
case "$MODEL" in claude-haiku-*) ;; *) echo "measure-credit: the list's haiku is $MODEL, which is no Haiku" >&2; exit 2 ;; esac
[ -n "$KEY" ] || { echo "measure-credit: no ANTHROPIC_API_KEY in the key source" >&2; exit 2; }

node "$REPO/scripts/api-lane/grant-snapshot.mjs" "$ACCOUNT" "$BEFORE" --read-at "$READ_AT" || exit 2

# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || exit 2
WORK="$(tmpdir)" || exit 2
trap 'rm -rf "$WORK"' EXIT
OUT="$WORK/out.json"
export HIMMEL_API_KIND=probe # gitleaks:allow (a run-kind label, not a key)
(cd "$WORK" && ANTHROPIC_API_KEY="$KEY" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT="$ACCOUNT" HIMMEL_API_KEY_ID="$KEY_ID" \
  HIMMEL_API_JOB_ID="measure-credit-$(date +%s)" HIMMEL_API_TOOLS="" \
  bash "$REPO/scripts/api-lane/claude-api.sh" -p "Reply with the single word: ok" \
    --model "$MODEL" --permission-mode default --max-budget-usd 0.05 --output-format json >"$OUT")
RC=$?
unset KEY
echo "launcher_rc=$RC"
# shellcheck disable=SC2016 # JavaScript template literals, not shell expansions
node -e '
  let r = {}; try { r = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); } catch {}
  for (const k of ["type", "subtype", "is_error", "terminal_reason", "api_error_status", "total_cost_usd", "num_turns"]) console.log(`${k}=${r[k] ?? ""}`);
  for (const [m, u] of Object.entries(r.modelUsage || {})) console.log(`model=${m} cost_usd=${u.costUSD} cost_basis=${u.costBasis ?? ""}`);
' "$OUT"
exit "$RC"
