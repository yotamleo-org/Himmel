#!/usr/bin/env bash
# evidence: a merge whose owed lines cannot be written to the owe spool ends with exit 29 and says to re-run, a re-run writes only the rows the spool lacks, the look-up counts a recorded line as missing when the re-run carries another line in its place, and the merge-rows helper warns with the ticket key on a garbled GitHub answer and on a PR that is not a number.
# verify: fix
# mutate: scripts/handover/merge-on-green.sh::out=$(python3 -I "$tool" spool --missing "$1"
# not-shown: the live merge call (https://cli.github.com/manual/gh_pr_merge) and the gate's refusals before it, with the one for identities that cannot be computed; the status-log row check, the exit 29 of a whole re-run with a missing line, rows of older versions, a renamed repository, a state folder that is no folder, a MERGED answer without a full head, the ready-check item and the close reader's own refusal, which the unit suites cover
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
mog="$src/scripts/handover/merge-on-green.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-10361.XXXXXX")" || fail "setup: no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/fh" "$w/state"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name fixture
git config --global user.email fixture
[ -f "$mog" ] && [ -f "$src/scripts/lib/merge-rows-effective.py" ] || fail "setup: no merge-on-green.sh or merge-rows-effective.py"

extract() { awk -v f="$1" '$0 ~ "^" f "\\(\\) \\{" { on = 1 } on { print } on && /^}/ { exit }' "$mog"; }
for fn in _merge_owe_spool _merge_owe_exit _merge_owe_ids_ok _partial_owed_identities _merge_owe_missing; do
    extract "$fn" > "$w/$fn.sh"
    [ -s "$w/$fn.sh" ] || fail "merge-on-green.sh has no $fn"
done

cat > "$w/harness.sh" <<EOF
set -u
himmel_repo="$src"
pr_num=91
sha=none
export TICKET_STATUS_STATE_DIR="$w/state"
. "$src/scripts/lib/ticket-status.sh"
. "$w/_merge_owe_spool.sh"
. "$w/_merge_owe_exit.sh"
partial_body=\$(printf '## Ticket coverage\n- run the proof: owed -> proof by 2026-12-20\n- %s: owed -> operator by 2026-12-21\n' "\${2:-rotate the key}")
[ -z "\${OWE_BODY:-}" ] || partial_body=\$OWE_BODY
_merge_owe_spool ACME-1 91 owner/repo "\${1:-}"
echo "owe=\$OWE_RESULT"
_merge_owe_exit
EOF

cat > "$w/lookup.sh" <<EOF
set -u
himmel_repo="$src"
export TICKET_STATUS_STATE_DIR="$w/state"
. "$src/scripts/lib/ticket-status.sh"
. "$w/_merge_owe_ids_ok.sh"
. "$w/_partial_owed_identities.sh"
. "$w/_merge_owe_missing.sh"
lines=\$(printf '## Ticket coverage\n- run the proof: owed -> proof by 2026-12-20\n- rotate the key: owed -> operator by 2026-12-21\n' | ts_owed_lines) || exit 1
ids=\$(_partial_owed_identities ACME-1 91 2 "\$lines") || exit 1
missing=\$(_merge_owe_missing "\$ids" 2 owner/repo) || exit 1
echo "recorded lines missing: \$missing"
EOF

spool="$w/state/owe-spool.jsonl"
mkdir -p "$spool"
echo "== the spool cannot be written: the run ends after the merge with exit"
bash "$w/harness.sh" > "$w/out" 2> "$w/err"
rc=$?
grep '^owe=' "$w/out"
echo "   exit $rc"
sed -n 's/.*\(re-run this same command on this station\).*/   \1/p' "$w/err"
bad=""
[ "$rc" -eq 29 ] || bad="$bad exit-$rc"
grep -q 're-run this same command on this station' "$w/err" || bad="$bad no-rerun-message"
rmdir "$spool"

echo "== no file can be written and the one owed line is long: the run ends after the merge with exit"
long=$(printf '%41000s' '' | tr ' ' a)
body=$(printf '## Ticket coverage\n- %s: owed -> operator by 2026-12-21\n' "$long")
full=$(trap '' XFSZ; ulimit -f 0; OWE_BODY="$body" bash "$w/harness.sh" 2>/dev/null)
rc=$?
echo "   $(printf '%s\n' "$full" | grep '^owe=') exit $rc"
[ "$rc" -eq 29 ] || bad="$bad full-exit-$rc"
[ "$full" = "owe=miss:1:write" ] || bad="$bad full-not-miss"
rm -f "$spool"

idents() { python3 -I -c 'import json,sys; print("\n".join(sorted(json.loads(l)["identity"] + " " + json.loads(l)["text"] for l in open(sys.argv[1]))))' "$spool"; }

echo "== the re-run writes the two rows"
bash "$w/harness.sh" if-absent > "$w/out" 2> "$w/err" || bad="$bad first-rerun-rc"
echo "   first: $(grep '^owe=' "$w/out") rows=$(wc -l < "$spool")"
grep -q '^owe=spooled:2$' "$w/out" || bad="$bad first-not-spooled-2"
[ "$(wc -l < "$spool")" -eq 2 ] || bad="$bad first-rows"
idents > "$w/both"
[ "$(wc -l < "$w/both")" -eq 2 ] || bad="$bad both-unreadable"

echo "== one of the two rows is gone: the re-run writes only the missing one"
tail -n +2 "$spool" > "$w/rest" && mv "$w/rest" "$spool"
[ "$(wc -l < "$spool")" -eq 1 ] || bad="$bad seed-rows"
bash "$w/harness.sh" if-absent > "$w/out" 2> "$w/err" || bad="$bad partial-rerun-rc"
echo "   partial: $(grep '^owe=' "$w/out") rows=$(wc -l < "$spool")"
grep -q '^owe=spooled:1$' "$w/out" || bad="$bad partial-not-spooled-1"
[ "$(wc -l < "$spool")" -eq 2 ] || bad="$bad partial-rows"
idents > "$w/after"
cmp -s "$w/both" "$w/after" || bad="$bad partial-rows-differ"

echo "== a further re-run finds both and writes none"
bash "$w/harness.sh" if-absent > "$w/out" 2> "$w/err" || bad="$bad second-rerun-rc"
echo "   second: $(grep '^owe=' "$w/out") rows=$(wc -l < "$spool")"
grep -q '^owe=present$' "$w/out" || bad="$bad not-present"
[ "$(wc -l < "$spool")" -eq 2 ] || bad="$bad second-rows"

echo "== one of the two lines is replaced before the re-run: the look-up finds the recorded one missing"
: > "$spool"
bash "$w/harness.sh" if-absent "renew the badge" > "$w/out" 2> "$w/err" || bad="$bad replaced-rerun-rc"
bash "$w/lookup.sh" > "$w/look" 2> "$w/err" || bad="$bad replaced-lookup-rc"
echo "   replaced: $(grep '^owe=' "$w/out") $(cat "$w/look")"
grep -q '^recorded lines missing: 1$' "$w/look" || bad="$bad replaced-line-not-missed"
bash "$w/harness.sh" if-absent > "$w/out" 2> "$w/err" || bad="$bad restored-rerun-rc"
bash "$w/lookup.sh" > "$w/look" 2> "$w/err" || bad="$bad restored-lookup-rc"
echo "   restored: $(grep '^owe=' "$w/out") $(cat "$w/look")"
grep -q '^recorded lines missing: 0$' "$w/look" || bad="$bad restored-line-missed"

echo "== the merge-rows helper on a garbled GitHub answer and on a PR that is not a number"
printf '%s\n' '#!/bin/sh' "printf 'garbage\\n'" > "$w/gh"
chmod +x "$w/gh"
printf '%s\n' '{"event":"merge","key":"ACME-1","pr":"77","head":"abc","result":"pending","stage":"pre-merge","contract":"no"}' \
    '{"event":"merge","key":"ACME-2","pr":"abc","head":"abc","result":"pending","stage":"pre-merge","contract":"no"}' > "$w/log"
MERGE_ROWS_GH="$w/gh" python3 -I "$src/scripts/lib/merge-rows-effective.py" "$w/log" > "$w/eff.out" 2> "$w/eff.err"
sed 's/^merge-rows-effective: warn: //' "$w/eff.err" | cut -c1-110 | sed 's#^#   #'
[ ! -s "$w/eff.out" ] || bad="$bad row-kept"
grep -q ' key=ACME-1$' "$w/eff.err" || bad="$bad no-warning-for-ACME-1"
grep -q ' key=ACME-2$' "$w/eff.err" || bad="$bad no-warning-for-ACME-2"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
