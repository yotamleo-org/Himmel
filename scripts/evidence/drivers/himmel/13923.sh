#!/usr/bin/env bash
# evidence: the retired modes of the two eval programs, the scorecard and the context table are refused as unknown, and the kept ones still answer.
# not-shown: the separate Linux and macOS caller inventory and any private commands outside the repository
# verify: fix
# mutate: scripts/eval/retrieval-eval/retrieval-eval.py::raise Usage("name a subcommand
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13923.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

retrieval="$repo/scripts/eval/retrieval-eval/retrieval-eval.py"
score="$repo/scripts/eval/review-panel/score.py"
table="$repo/scripts/t3/thread-context-table.sh"

run() { out="$(HOME="$tmp" PYTHONDONTWRITEBYTECODE=1 "$@" 2>&1)"; rc=$?; printf '%s -> rc %s: %s\n' "$name" "$rc" "$(printf '%s\n' "$out" | tail -n 1 | sed "s|$repo|<repo>|g; s|$tmp|<tmp>|g")"; }
refused() { { [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -qF -- "$1"; } || fail "$name is not refused as unknown"; }

for m in mine-luna vault-report; do
    name="retrieval-eval $m"; run python3 "$retrieval" "$m" --help; refused "invalid choice"
done
name="score compare-paired"; run python3 "$score" compare-paired --help; refused "invalid choice"
name="fleet-scorecard --exposure-screen"; run bash "$repo/scripts/lanes/bench/scorecard/fleet-scorecard.sh" --exposure-screen "$tmp/none"; refused "unrecognized arguments"
for m in window inventory coverage routing; do
    name="thread-context-table --$m"; run bash "$table" "--$m" 2026-01-01T00:00:00Z 2026-01-02T00:00:00Z; refused "unrecognized arguments"
done
name="thread-context-table --roster"; run bash "$table" --roster "$tmp/none"; refused "unrecognized arguments"

name="retrieval-eval without a subcommand"; run python3 "$retrieval"
{ [ "$rc" -eq 64 ] && printf '%s' "$out" | grep -qF "name a subcommand"; } || fail "$name does not ask for one"
name="retrieval-eval check"; run python3 "$retrieval" check --help; [ "$rc" -eq 0 ] || fail "$name does not answer"
name="score lint"; run python3 "$score" lint --help; [ "$rc" -eq 0 ] || fail "$name does not answer"
name="thread-context-table --counts"; run bash "$table" --counts; [ "$rc" -eq 0 ] || fail "$name does not answer"

echo "EVIDENCE-CLAIM holds"
