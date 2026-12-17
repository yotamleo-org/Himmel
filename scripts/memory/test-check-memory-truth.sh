#!/usr/bin/env bash
# shellcheck disable=SC2016
KP=HIMMEL
set -uo pipefail

CHECK="$(cd "$(dirname "$0")" && pwd)/check-memory-truth.sh"

FAILED=0; SB="$(mktemp -d "${TMPDIR:-/tmp}/memtruth.XXXXXX")" || exit 2
[ -d "$SB" ] || exit 2
trap 'chmod -R u+rwx "$SB" 2>/dev/null; rm -rf "$SB"' EXIT
MEM="$SB/mem"; REPO="$SB/repo"; MIRROR="$SB/mirror"; LEDGER="$SB/ledger"
export MEMORY_TRUTH_LEDGER="$SB/no-ledger"

ok() { if "${@:2}"; then echo "PASS $1"; else echo "FAIL $1"; FAILED=1; fi; }
assert_rc() { if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 (want $2, got $3)"; FAILED=1; fi; }
has() { grep -qF -- "$2" <<< "$1"; }
lacks() { ! grep -qF -- "$2" <<< "$1"; }

mkdir -p "$REPO/scripts/handover/chief" "$REPO/docs" "$MIRROR/HIMMEL" "$REPO/scripts/models"
printf '%s\n' '{"version":1,"updated":"2026-12-01","family_defaults":{"gpt":"gpt-6.2-sol","opus":"claude-opus-5-5"},"models":[{"id":"gpt-6.2-sol","family":"gpt","line":"gpt:sol","version":"6.2","status":"current"},{"id":"claude-opus-5-5","family":"opus","line":"claude:opus","version":"5.5","status":"current"}]}' > "$REPO/scripts/models/supported-models.json" || exit 1
printf 'x\n' > "$REPO/scripts/handover/chief/chief.sh"
printf 'x\n' > "$REPO/docs/guide.md"
printf 'x\n' > "$REPO/README.md"
printf '*.local.json\n' > "$REPO/.gitignore"
g() { git -C "$REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
if ! { g init -q -b main && g add -A && g commit -qm fixture; }; then echo "FAIL fixture repo"; exit 1; fi
printf -- '---\nkey: "%s-9032"\nstatusCategory: "Done"\n---\n' "$KP" > "$MIRROR/HIMMEL/${KP}-9032.md"
printf -- '---\nkey: "%s-77"\nstatusCategory: "In Progress"\n---\n' "$KP" > "$MIRROR/HIMMEL/${KP}-77.md"

note() { printf -- '---\nname: %s\n---\n\n%s\n' "${1%.md}" "$2" > "$MEM/$1"; }
fresh() { rm -rf "$MEM"; mkdir -p "$MEM"; printf '# Memory index\n' > "$MEM/MEMORY.md"; }
run() { out="$(MEMDIR="$MEM" MEMORY_TRUTH_REPO="$REPO" MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$MIRROR" JIRA_PROJECT_KEY=HIMMEL bash "$CHECK" 2>&1)"; rc=$?; }

echo "== T1 a note naming a path missing on main fails"
fresh; note dead.md 'Run `scripts/handover/console/console.sh next` to hand over.'
run
assert_rc "T1 rc" 1 "$rc"
ok "T1 names the dead path" has "$out" "dead-path dead.md:5 scripts/handover/console/console.sh"

echo "== T2 a note naming a path present on main passes"
fresh; note live.md 'Run `scripts/handover/chief/chief.sh next`; read docs/guide.md first.'
run
assert_rc "T2 rc" 0 "$rc"
ok "T2 no finding" lacks "$out" "dead-path"

echo "== T3 a wait-on ticket the mirror shows Done is reported; an open one is not"
fresh
note waits.md 'CR work and sweeps sync with '"${KP}"'-9032 design first.
Eval work waits on '"${KP}"'-77.
A judge waiting on CI burns cache ('"${KP}"'-9032). "Never wait on time." '"${KP}"'-9032 sat for days.'
printf -- '- [CR](waits.md) — CR/eval work + sweeps wait on 9032\n' >> "$MEM/MEMORY.md"
run
assert_rc "T3 rc" 1 "$rc"
ok "T3 the Done key is reported" has "$out" "closed-wait waits.md:5 ${KP}-9032"
ok "T3 a bare number after 'wait on' in the index is reported" has "$out" "closed-wait MEMORY.md:2 ${KP}-9032"
ok "T3 the open key is not" lacks "$out" "${KP}-77"
ok "T3 a key outside the phrase's clause is not" lacks "$out" "waits.md:7"

echo "== T4 an Incident line records history and is not judged"
fresh; note hist.md 'Run `scripts/handover/chief/chief.sh next`.
Incident 2026-09-22: the old console script path failed with No such file; scripts/handover/console/console.sh is gone.'
run
assert_rc "T4 rc" 0 "$rc"

echo "== T4b an Incident paragraph is skipped to its blank line, and no further"
fresh; note wrap.md 'Incident 2026-09-22: the merge gate failed and
docs/mergeable.yml was missing from the checkout, so it stayed red.'
run
assert_rc "T4b a wrapped incident line names nothing" 0 "$rc"
fresh; note wrap2.md 'Incident 2026-09-22: the merge gate failed and
docs/mergeable.yml was missing.

Read scripts/handover/console/console.sh after the blank line.'
run
assert_rc "T4b a path after the blank line is judged" 1 "$rc"
ok "T4b only the later path is reported" has "$out" "dead-path wrap2.md:8 scripts/handover/console/console.sh"
ok "T4b the wrapped path is not" lacks "$out" "mergeable.yml"
fresh; note items.md '- Incident 2026-09-22: the merge gate failed and
  docs/mergeable.yml was missing.
- Read scripts/handover/console/console.sh before a hand-over.'
run
assert_rc "T4b the next list item is judged" 1 "$rc"
ok "T4b only the later item is reported" has "$out" "dead-path items.md:7 scripts/handover/console/console.sh"
ok "T4b the wrapped path of the incident item is not" lacks "$out" "mergeable.yml"
fresh; note plus.md '- Incident 2026-09-22: the merge gate failed and
  docs/mergeable.yml was missing.
+ Read scripts/handover/console/console.sh before a hand-over.'
run
ok "T4b a plus item ends the incident" has "$out" "dead-path plus.md:7 scripts/handover/console/console.sh"
fresh; note ordered.md '- Incident 2026-09-22: the merge gate failed and
  docs/mergeable.yml was missing.
1. Read scripts/handover/console/console.sh before a hand-over.'
run
ok "T4b an ordered item ends the incident" has "$out" "dead-path ordered.md:7 scripts/handover/console/console.sh"
fresh; note marks.md '+ Incident 2026-09-22: the merge gate failed and
  docs/mergeable.yml was missing.
1. Incident 2026-09-23: scripts/handover/console/console.sh is gone.'
run
assert_rc "T4b a plus or ordered Incident item is skipped like a dash one" 0 "$rc"
fresh; note nocolon.md '- Incident 2026-09-22 follow-up: read scripts/handover/console/console.sh first.'
run
assert_rc "T4b an Incident date with no colon is not an incident line" 1 "$rc"

echo "== T5 placeholders, globs, URLs, ignored files, prose and paths outside the repo are not repo paths"
fresh; note shapes.md 'See `scripts/<name>.sh`, scripts/hooks/*.sh, https://example.com/scripts/nope.sh, ~/scripts/nope.sh and /opt/scripts/nope.sh; luna 30-Resources/Tech/x.md.
Local scripts/lanes/lanes.local.json, ANY docs/audit work, README.md/guide/rules, scripts/cr/test- suites.'
run
assert_rc "T5 rc" 0 "$rc"
note gone.md 'The `docs/audit` folder and scripts/handover/console/ are gone.'
run
ok "T5 a backticked two-part dir is judged" has "$out" "dead-path gone.md:5 docs/audit"
ok "T5 a trailing-slash dir is judged" has "$out" "dead-path gone.md:5 scripts/handover/console"

echo "== T6 a topic file whose name marks it sensitive is never opened"
fresh; note github-read-tokens.md 'scripts/handover/console/console.sh'
chmod 000 "$MEM/github-read-tokens.md"
run
chmod 600 "$MEM/github-read-tokens.md"
assert_rc "T6 rc" 0 "$rc"
ok "T6 no read error on the unreadable file" lacks "$out" "Permission denied"
ok "T6 counts it as skipped" has "$out" "1 skipped as sensitive"

echo "== T7 the check only reports: the store is byte-identical after a run with findings"
fresh; note dead.md 'Run `scripts/handover/console/console.sh next`.'
before="$(cd "$MEM" && ls -la && cat ./*.md)"
run
after="$(cd "$MEM" && ls -la && cat ./*.md)"
assert_rc "T7 rc" 1 "$rc"
ok "T7 store unchanged" test "$before" = "$after"

echo "== T8 every wait phrase on a line is judged, not only the first"
fresh; note two.md 'Eval waits on '"${KP}"'-77; CR syncs with '"${KP}"'-9032 first.'
run
ok "T8 the second phrase's Done key is reported" has "$out" "closed-wait two.md:5 ${KP}-9032"

echo "== T9 a note that cannot be read stops the run instead of passing it"
fresh; note locked.md 'Run `scripts/handover/console/console.sh next`.'
chmod 000 "$MEM/locked.md" || { echo "FAIL T9 fixture chmod"; FAILED=1; }
if [ -r "$MEM/locked.md" ]; then
    echo "SKIP T9 this user can read a mode-000 file"
else
    run
    assert_rc "T9 rc" 2 "$rc"
fi
chmod 600 "$MEM/locked.md"

echo "== T10 a symlink is never followed, whatever its name"
fresh; printf 'scripts/handover/console/console.sh\n' > "$SB/outside.md"
ln -s "$SB/outside.md" "$MEM/innocent.md" && [ -L "$MEM/innocent.md" ] || { echo "FAIL T10 fixture symlink"; FAILED=1; }
run
assert_rc "T10 rc" 0 "$rc"

echo "== T11 no mirror while a note waits on a ticket is a setup error, never a pass"
fresh; note waits.md 'Eval work waits on '"${KP}"'-9032.'
out="$(MEMDIR="$MEM" MEMORY_TRUTH_REPO="$REPO" MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$SB/no-mirror" JIRA_PROJECT_KEY=HIMMEL bash "$CHECK" 2>&1)"; rc=$?
assert_rc "T11 rc" 2 "$rc"
ok "T11 names the missing mirror" has "$out" "Jira mirror missing or unreadable"
chmod 000 "$MIRROR/HIMMEL/${KP}-9032.md" || { echo "FAIL T11 fixture chmod"; FAILED=1; }
if [ -r "$MIRROR/HIMMEL/${KP}-9032.md" ]; then
    echo "SKIP T11 unreadable ticket: this user can read a mode-000 file"
else
    run
    assert_rc "T11 an unreadable ticket file is unverified, never open" 2 "$rc"
fi
chmod 644 "$MIRROR/HIMMEL/${KP}-9032.md"
note dead.md 'Run `scripts/handover/console/console.sh next`.'
out="$(MEMDIR="$MEM" MEMORY_TRUTH_REPO="$REPO" MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$SB/no-mirror" JIRA_PROJECT_KEY=HIMMEL bash "$CHECK" 2>&1)"; rc=$?
assert_rc "T11 a dead path still reports without the mirror" 1 "$rc"
ok "T11 the dead path is listed" has "$out" "dead-path dead.md:5 scripts/handover/console/console.sh"
ok "T11 the unchecked tickets are still named" has "$out" "tickets were not checked"

echo "== T12 a note naming a retired model id is reported; a current id, an Incident line and a quoted line are not"
fresh; note models.md 'Run the critics on gpt-5.6-sol.
Pin the critic to gpt-6.2-sol.
Incident 2026-09-22: the critic ran on gpt-5.6-sol and timed out.

> gpt-6.1-sol said: retry.
Then Opus 4.8 and claude-opus-5-5.'
run
assert_rc "T12 rc" 1 "$rc"
ok "T12 the retired id is reported" has "$out" "stale-model models.md:5 gpt-5.6-sol"
ok "T12 a prose name of an old model is reported" has "$out" "stale-model models.md:10 claude-opus-4-8"
ok "T12 the current id is not" lacks "$out" "models.md:6"
ok "T12 the Incident line is not" lacks "$out" "models.md:7"
ok "T12 a quoted line is not" lacks "$out" "models.md:9"
ok "T12 a current Claude id is not" lacks "$out" "claude-opus-5-5"
ok "T12 the summary counts the two findings" has "$out" "2 finding(s)"

echo "== T12b an Incident paragraph is skipped whole for a retired model; the lines after it are not"
fresh; note wrapmodel.md 'Incident 2026-09-22: the critic timed out and
the retry ran on gpt-5.6-sol as well.

Run the critics on gpt-5.6-sol.
- Incident 2026-09-23: the first line is fine
  but the wrap names gpt-6.1-sol.
- Pin gpt-6.1-sol here.'
run
assert_rc "T12b rc" 1 "$rc"
ok "T12b the wrapped incident line names nothing" lacks "$out" "wrapmodel.md:6 "
ok "T12b a retired model after the blank line is reported" has "$out" "stale-model wrapmodel.md:8 gpt-5.6-sol"
ok "T12b the wrapped line of an incident item names nothing" lacks "$out" "wrapmodel.md:10 "
ok "T12b a retired model in the next list item is reported" has "$out" "stale-model wrapmodel.md:11 gpt-6.1-sol"
ok "T12b the summary counts the two findings" has "$out" "2 finding(s)"

echo "== T13 a re-pinned registry makes the id the note names stale"
fresh; note pin.md 'Critics run on gpt-6.2-sol.'
run
assert_rc "T13 rc before the re-pin" 0 "$rc"
jq '.family_defaults.gpt = "gpt-6.3-sol" | (.models[] | select(.id == "gpt-6.2-sol")) |= (.id = "gpt-6.3-sol" | .version = "6.3")' "$REPO/scripts/models/supported-models.json" > "$SB/repin.json" && mv "$SB/repin.json" "$REPO/scripts/models/supported-models.json" || exit 1
g commit -qam repin
run
assert_rc "T13 rc after the re-pin" 1 "$rc"
ok "T13 the old pin is reported" has "$out" "stale-model pin.md:5 gpt-6.2-sol"
g rm -q -f scripts/models/supported-models.json && g commit -qm 'drop list'
run
assert_rc "T13 a missing registry on the ref is a setup error" 2 "$rc"
ok "T13 names the missing registry" has "$out" "cannot read the model registry scripts/models/supported-models.json"

{ g checkout -q HEAD~1 -- scripts/models/supported-models.json && g commit -qm 'restore list'; } || { echo "FAIL restore the registry"; exit 1; }
tab="$(printf '\t')"
ledger() { rm -rf "$LEDGER"; mkdir -p "$LEDGER"; printf 'note\tline\tverdict\taction\told text\tevidence\tnew text\n' > "$LEDGER/c1.tsv"; }
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7" >> "$LEDGER/c1.tsv"; }
runk() { out="$(MEMORY_TRUTH_LEDGER="$LEDGER" MEMDIR="$MEM" MEMORY_TRUTH_REPO="$REPO" MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$MIRROR" JIRA_PROJECT_KEY=HIMMEL bash "$CHECK" 2>"$SB/err")"; rc=$?; err="$(cat "$SB/err")"; }
WRONG='The merge queue runs on the Mac mini only'
RIGHT='The merge queue runs on the station'

echo "== T14 a corrected line that returns is reported in its own note and in another note, by names and numbers only"
fresh; ledger; row a.md 5 wrong applied "$WRONG" 'ev: queue moved' "$RIGHT"
note a.md "- $WRONG."
note b.md "Intro.
- $WRONG, they say."
note c.md "- $RIGHT."
runk
assert_rc "T14 rc" 1 "$rc"
ok "T14 same note as the row names" has "$out" "known-wrong a.md:5 c1.tsv:2"
ok "T14 another note" has "$out" "known-wrong b.md:6 c1.tsv:2"
ok "T14 the corrected line is not" lacks "$out" "c.md"
ok "T14 no note text printed" lacks "$out" "merge queue"
ok "T14 no ledger text printed" lacks "$out$err" "queue moved"
ok "T14 the summary counts both" has "$out" "2 finding(s)"
ok "T14 the summary counts the ledger rows" has "$out" "known-wrong: 1 ledger row(s) used, 0 malformed row(s) skipped"
ok "T14 nothing on stderr" test -z "$err"

echo "== T15 an abbreviated row matches a line that holds every piece in order"
fresh; ledger; row notes.md 3 wrong applied 'The merge queue runs ... on the Mac mini only' ev "$RIGHT"
note ab.md '- The merge queue runs wherever the chief points it, on the Mac mini only.'
note ba.md '- Work stays on the Mac mini only, so The merge queue runs elsewhere.'
runk
assert_rc "T15 rc" 1 "$rc"
ok "T15 the in-order line is reported" has "$out" "known-wrong ab.md:5 c1.tsv:2"
ok "T15 the out-of-order line is not" lacks "$out" "ba.md"

echo "== T16 rows that must not be used"
fresh; ledger
row notes.md 3 wrong applied 'too short to trust' ev 'fine'
row notes.md 3 wrong applied "$WRONG" ev "$WRONG, but only on Tuesdays"
row notes.md 3 wrong proposed "$WRONG" ev "$RIGHT"
note short.md '- too short to trust'
note same.md "- $WRONG"
runk
assert_rc "T16 rc" 0 "$rc"
ok "T16 says the kind is not configured" has "$err" "known-wrong is not configured"
ok "T16 no finding" lacks "$out" "known-wrong "

echo "== T17 a secret-named note is counted, never opened; spaces fold; an Incident paragraph is skipped"
fresh; ledger; row notes.md 3 wrong applied "$WRONG" ev "$RIGHT"
note github-read-tokens.md "- $WRONG"
chmod 000 "$MEM/github-read-tokens.md"
note spaced.md "- The  merge queue   runs on the Mac${tab}mini only"
note inc.md "Incident 2026-09-22: $WRONG,
wrapped line: $WRONG.

- $WRONG"
runk
chmod 600 "$MEM/github-read-tokens.md"
assert_rc "T17 rc" 1 "$rc"
ok "T17 the secret note is not opened" lacks "$out$err" "Permission denied"
ok "T17 the secret note is skipped" has "$out" "1 skipped as sensitive"
ok "T17 the secret note is not reported" lacks "$out" "github-read-tokens"
ok "T17 folded spaces match" has "$out" "known-wrong spaced.md:5 c1.tsv:2"
ok "T17 the Incident paragraph is not reported" lacks "$out" "inc.md:5"
ok "T17 and not its wrapped line" lacks "$out" "inc.md:6"
ok "T17 the line after the blank line is" has "$out" "known-wrong inc.md:8 c1.tsv:2"

echo "== T18 a malformed row is skipped and counted, never fatal; a CRLF ledger works"
fresh; ledger; row notes.md 3 wrong applied "$WRONG" ev "$RIGHT"
printf 'broken\trow\n' >> "$LEDGER/c1.tsv"
note a.md "- $WRONG"
runk
assert_rc "T18 rc" 1 "$rc"
ok "T18 the good row still reports" has "$out" "known-wrong a.md:5 c1.tsv:2"
ok "T18 the summary counts the malformed row" has "$out" "1 malformed row(s) skipped"
fresh; ledger; printf 'notes.md\t3\twrong\tapplied\t%s\tev\t%s\r\n' "$WRONG" "$RIGHT" >> "$LEDGER/c1.tsv"
note a.md "- $WRONG"
runk
ok "T18 a CRLF row matches" has "$out" "known-wrong a.md:5 c1.tsv:2"

echo "== T18b a row with an extra column is malformed, never matched on a prefix"
fresh; ledger
printf 'notes.md\t3\twrong\tapplied\t%s\t%s\tev\t%s\n' "$WRONG" "tail" "$RIGHT" >> "$LEDGER/c1.tsv"
note a.md "- $WRONG is not what the row said."
runk
assert_rc "T18b rc" 0 "$rc"
ok "T18b the extra-column row is counted malformed" has "$out" "1 malformed row(s) skipped"

echo "== T18c an unreadable ledger file is skipped with a note; the other files and kinds still run"
fresh; ledger; row notes.md 3 wrong applied "$WRONG" ev "$RIGHT"
printf 'note\tline\tverdict\taction\told text\tevidence\tnew text\n' > "$LEDGER/c2.tsv"
chmod 000 "$LEDGER/c2.tsv" || { echo "FAIL T18c fixture chmod"; FAILED=1; }
note a.md "- $WRONG"
note dead.md 'Run `scripts/handover/console/console.sh next`.'
runk
if [ -r "$LEDGER/c2.tsv" ]; then readable=1; else readable=0; fi
chmod 600 "$LEDGER/c2.tsv"
if [ "$readable" = 1 ]; then
    echo "SKIP T18c this user can read a mode-000 file"
else
    assert_rc "T18c rc" 1 "$rc"
    ok "T18c names the skipped file" has "$err" "ledger file not readable, skipped: c2.tsv"
    ok "T18c the readable ledger still reports" has "$out" "known-wrong a.md:5 c1.tsv:2"
    ok "T18c the old kinds still report" has "$out" "dead-path dead.md:5"
fi

echo "== T19 with no ledger the three existing kinds print what they printed before, and the exit code is the same"
fresh; note dead.md 'Run `scripts/handover/console/console.sh next`.'
rm -rf "$LEDGER"
runk
assert_rc "T19 rc" 1 "$rc"
ok "T19 stdout is the old output" test "$out" = "dead-path dead.md:5 scripts/handover/console/console.sh
memory-truth: 1 finding(s) in 2 note(s) checked against main; 0 skipped as sensitive"
ok "T19 one stderr line says the kind is not configured" test "$err" = "memory-truth: known-wrong is not configured: no usable row in the correction ledger $LEDGER"
fresh; note live.md 'Run `scripts/handover/chief/chief.sh next`.'
runk
assert_rc "T19 a clean store still exits 0" 0 "$rc"
mkdir -p "$LEDGER"
runk
assert_rc "T19 an empty ledger folder changes nothing" 0 "$rc"

if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
