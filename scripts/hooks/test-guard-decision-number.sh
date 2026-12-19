#!/usr/bin/env bash
# Suite for guard-decision-number.sh: a Write may not give a decision
# file a number another file or the ledger already holds, and may not touch a verbatim-disposition file.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
HOOK="${GUARD_DECISION_NUMBER_HOOK:-$HERE/guard-decision-number.sh}"
SETTINGS="$REPO/.claude/settings.json"
REFS="$REPO/scripts/handover/chief-kit/fixtures/ruling-refs.tsv"
# shellcheck source=lib/testlib-path-forms.sh
. "$HERE/lib/testlib-path-forms.sh"

for t in jq git; do
    command -v "$t" >/dev/null 2>&1 || { echo "FATAL: $t not on PATH"; exit 1; }
done

T=$(mktemp -d -t guard-decision-number.XXXXXX) || { echo "FATAL: mktemp -d failed"; exit 1; }
T=$(cd -P "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

BUCKET="$T/bucket"
D="$BUCKET/specs/decisions"
mkdir -p "$D"
printf 'one\n' > "$D/verbatim-decision-1245-first.txt"
printf '{"id": 1245, "date": "2026-11-23", "line": "a ruling", "status": "in-force", "path": "specs/decisions/verbatim-decision-1245-first.txt"}\n' > "$D/rulings-in-force.jsonl"
printf '{"id": 1300, "date": "2026-11-29", "line": "reserved by next-id; no ruling recorded yet", "status": "done", "path": "-"}\n' >> "$D/rulings-in-force.jsonl"
ln -s "$BUCKET" "$T/bucket-link"
ln -s "$D" "$T/decisions-link"
mkdir -p "$T/elsewhere"

payload() { jq -cn --arg p "$1" --arg t "${2:-Write}" '{tool_name: $t, tool_input: {file_path: $p, content: "x"}}'; }

run() {
    local ef="$T/err"
    OUT=$(printf '%s' "$1" | bash "$HOOK" 2>"$ef"); RC=$?
    ERR=$(cat "$ef")
}

denies() {
    local label=$1 path=$2 needle=$3
    run "$(payload "$path")"
    if [ "$RC" = 2 ] && printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 \
        && case "$ERR" in *"$needle"*) true ;; *) false ;; esac; then
        ok "$label"
    else
        bad "$label (rc=$RC, want 2 naming '$needle'; stderr: $ERR)"
    fi
}

passes() {
    local label=$1 path=$2
    run "$(payload "$path")"
    if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "$label"; else bad "$label (rc=$RC, stdout: $OUT, stderr: $ERR)"; fi
}

echo "=== rows: a second file for a used number"
denies "R1 a second 1245 file is refused, naming the existing one" "$D/verbatim-decision-1245-second.txt" "verbatim-decision-1245-first.txt"
denies "R1b the refusal names next-id" "$D/verbatim-decision-1245-second.txt" "next-id"
denies "R5 a -copied twin is refused" "$D/verbatim-decision-1245-first-copied.txt" "verbatim-decision-1245-first.txt"

echo "=== rows: a number with a placeholder passes, a hand-picked one does not"
passes "R2 a number with a next-id placeholder passes (negative control)" "$D/verbatim-decision-1300-new.txt"
denies "R3 a hand-picked number with no placeholder or row is refused, naming next-id" "$D/verbatim-decision-1400-new.txt" "rulings-in-force.sh next-id"
denies "R3b a name with no number is refused" "$D/verbatim-decision-QR-9001-new.txt" "next-id"
denies "R4 a leading-zero name is refused" "$D/verbatim-decision-01300-new.txt" "next-id"

echo "=== rows: dispositions and rewrites"
denies "R6 a new verbatim-disposition file is refused, naming dispose new" "$D/verbatim-disposition-ACME-1-2026-11-29-AB.txt" "dispose new"
printf 'x\n' > "$D/verbatim-disposition-ACME-2-2026-11-29-AB.txt"
denies "R6b rewriting an existing verbatim-disposition file is refused" "$D/verbatim-disposition-ACME-2-2026-11-29-AB.txt" "dispose new"
passes "R7 rewriting an existing decision path passes" "$D/verbatim-decision-1245-first.txt"
passes "R7b a file that is no decision file passes" "$D/renumbered.jsonl"
passes "R7c a decision-named file outside specs/decisions passes" "$T/elsewhere/verbatim-decision-1245-x.txt"

echo "=== rows: every refusal holds in every path form"
form_rows() {
    local label=$1 name=$2 needle=$3
    denies "$label: relative path" "specs/decisions/$name" "$needle"
    denies "$label: .. segments" "$D/../decisions/../decisions/$name" "$needle"
    denies "$label: doubled slash" "$BUCKET//specs//decisions//$name" "$needle"
    denies "$label: symlinked bucket" "$T/bucket-link/specs/decisions/$name" "$needle"
    denies "$label: symlinked decisions dir" "$T/decisions-link/$name" "$needle"
}
cd "$BUCKET" || { echo "FATAL: cannot cd $BUCKET"; exit 1; }
form_rows "R8a second 1245" "verbatim-decision-1245-second.txt" "verbatim-decision-1245-first.txt"
form_rows "R8b hand-picked number" "verbatim-decision-1400-new.txt" "next-id"
form_rows "R8c leading zero" "verbatim-decision-01245-new.txt" "next-id"
form_rows "R8d -copied twin" "verbatim-decision-1245-first-copied.txt" "verbatim-decision-1245-first.txt"
form_rows "R8e disposition" "verbatim-disposition-ACME-1-2026-11-29-AB.txt" "dispose new"
passes "R8f the placeholder control holds through a symlinked bucket" "$T/bucket-link/specs/decisions/verbatim-decision-1300-new.txt"
cd "$T" || exit 1

echo "=== rows: every path_forms spelling of a refused path gets the plain spelling's refusal"
mkdir -p "$T/scratch"
spelled() {
    local label=$1 name=$2 needle=$3 form forms nform=0
    forms=$(path_forms "$D/$name" "$T/scratch")
    while IFS= read -r form; do
        [ -n "$form" ] || continue
        nform=$((nform + 1))
        denies "$label: $form" "$form" "$needle"
    done <<EOF
$forms
EOF
    if [ "$nform" -ge 5 ]; then ok "$label: $nform spellings tried"; else bad "$label: only $nform spellings tried"; fi
}
spelled "PF1 second 1245" "verbatim-decision-1245-second.txt" "verbatim-decision-1245-first.txt"
spelled "PF2 hand-picked number" "verbatim-decision-1400-new.txt" "next-id"
spelled "PF3 disposition" "verbatim-disposition-ACME-1-2026-11-29-AB.txt" "dispose new"

echo "=== rows: every ref of the shared fixture list"
nref=0
while IFS=$'\t' read -r ref kind _key; do
    [ "$kind" = ref ] || continue
    nref=$((nref + 1))
    denies "R9 verbatim-disposition-$ref.txt is denied" "$D/verbatim-disposition-$ref.txt" "dispose new"
done < "$REFS"
if [ "$nref" -ge 1 ]; then ok "R9 the fixture list gave $nref ref lines"; else bad "R9 the fixture list has no ref lines"; fi

echo "=== rows: payload shapes"
run 'not json'
if [ "$RC" = 0 ]; then ok "P1 a payload that is not JSON passes (nothing names a decision file)"; else bad "P1 rc=$RC"; fi
run "$(jq -cn '{tool_name: "Write", tool_input: {}}')"
if [ "$RC" = 0 ]; then ok "P2 a payload with no file_path passes"; else bad "P2 rc=$RC"; fi
run "$(payload "$D/verbatim-decision-1245-second.txt" Edit)"
if [ "$RC" = 2 ]; then ok "P3 an Edit creating a second 1245 file is refused too"; else bad "P3 rc=$RC"; fi

echo "=== rows: the fail-closed branches"
BASH_BIN=$(command -v bash)
mkdir -p "$T/nojq"
ln -s "$(command -v cat)" "$T/nojq/cat"
run_nojq() { OUT=$(printf '%s' "$1" | PATH="$T/nojq" "$BASH_BIN" "$HOOK" 2>"$T/err"); RC=$?; ERR=$(cat "$T/err"); }
run_nojq "$(payload "$D/verbatim-decision-1400-new.txt")"
if [ "$RC" = 2 ] && case "$ERR" in *"jq is not on PATH"*) true ;; *) false ;; esac; then
    ok "F1 with no jq on PATH a write naming a decision file is refused"
else
    bad "F1 rc=$RC stderr: $ERR"
fi
run_nojq "$(payload "$T/elsewhere/notes.md")"
if [ "$RC" = 0 ]; then ok "F1b with no jq on PATH a write naming no decision file passes (control)"; else bad "F1b rc=$RC"; fi
run "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$D/verbatim-decision-1400-new.txt\""
if [ "$RC" = 2 ] && case "$ERR" in *"cannot be parsed"*) true ;; *) false ;; esac; then
    ok "F2 an unparsable payload that names a decision file is refused"
else
    bad "F2 rc=$RC stderr: $ERR"
fi
run "{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$T/elsewhere/notes.md\""
if [ "$RC" = 0 ]; then ok "F2b an unparsable payload that names no decision file passes (control)"; else bad "F2b rc=$RC"; fi
D2="$T/bucket2/specs/decisions"
mkdir -p "$D2"
denies "F3 a bucket with no ledger refuses a new number" "$D2/verbatim-decision-7-new.txt" "next-id"
printf 'not json\n' > "$D2/rulings-in-force.jsonl"
denies "F3b a malformed ledger refuses a new number" "$D2/verbatim-decision-7-new.txt" "next-id"
printf '{"id": 7, "date": "2026-11-29", "line": "reserved by next-id; no ruling recorded yet", "status": "done", "path": "-"}\n' > "$D2/rulings-in-force.jsonl"
passes "F3c the same bucket with a row for the number passes (control)" "$D2/verbatim-decision-7-new.txt"
chmod 000 "$D2/rulings-in-force.jsonl"
if [ -r "$D2/rulings-in-force.jsonl" ]; then
    ok "F3d skipped: this user reads a mode 000 file"
else
    denies "F3d an unreadable ledger refuses a new number" "$D2/verbatim-decision-7-new.txt" "next-id"
fi
chmod 600 "$D2/rulings-in-force.jsonl"

echo "=== rows: wiring"
n=$(node "$REPO/scripts/hooks/wire-hook-bash.mjs" --expand "$SETTINGS" | jq -r '[.hooks.PreToolUse[] | select(.matcher == "Edit|Write|MultiEdit|NotebookEdit") | .hooks[].command | select(contains("guard-decision-number.sh"))] | length')
if [ "$n" = 1 ]; then ok "W1 the Edit|Write|MultiEdit|NotebookEdit chain wires the guard once"; else bad "W1 wired $n times"; fi

echo
echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
