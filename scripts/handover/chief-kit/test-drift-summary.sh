#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines
# test-drift-summary.sh — Exercises drift-summary.mjs (rows sorted into real, known checker bug
# and transient; stale and unknown; the team-mode key) and known-bugs-sync.sh (the known-bug
# file kept in step with the checker ticket's Jira links, the newer edit winning).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUM="${DRIFT_SUMMARY:-$HERE/drift-summary.mjs}"
SYNC="${KNOWN_BUGS_SYNC:-$HERE/known-bugs-sync.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3')" ;; *) pass "$1" ;; esac; }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (got '$2', want '$3')"; }
touch_at() { TZ=UTC touch -t "$(TZ=UTC date -d "@$2" +%Y%m%d%H%M.%S 2>/dev/null || TZ=UTC date -r "$2" +%Y%m%d%H%M.%S)" "$1"; }

# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh"
git_env_scrub

WORK="$(mktemp -d "${TMPDIR:-/tmp}/drift-summary-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home"; mkdir -p "$HOME"
export HIMMEL_CONFIG_DIR="$WORK/conf"; mkdir -p "$HIMMEL_CONFIG_DIR"
unset JIRA_PROJECT_KEY HIMMEL_JIRA_MIRROR
MIR="$WORK/mirror"; mkdir -p "$MIR"
NOW=1792000000

mirror() {
    printf -- '---\nkey: "%s"\nstatus: "%s"\nstatusCategory: "%s"\n---\n' "$1" "$2" "$2" > "$MIR/$1.md"
}
mirror PROJ-7980 "To Do"

DRIFT="$WORK/focus-drift.txt"
KNOWN="$WORK/known.tsv"
export DRIFT_SUMMARY_KNOWN="$KNOWN"
printf '# checker\tclass\tkey\tedited-at\n' > "$KNOWN"
for row in 'DERIVE-MISMATCH PROJ-7848' 'UNOWNED PROJ-7848' 'WORKER-COMMENT PROJ-7848' 'UNOWNED PROJ-7588'; do
    printf 'PROJ-7980\t%s\t%s\t2026-10-28T22:00:00Z\n' "${row% *}" "${row#* }" >> "$KNOWN"
done
cat > "$DRIFT" <<'EOF'
VERSION-DRIFT PROJ-6691 Done in v1.1.4, current v1.1.3 | writer=release-manager | fix=x
VERSION-DRIFT PROJ-7891 Done in v1.1.4, current v1.1.3 | writer=release-manager | fix=x
VERSION-DRIFT PROJ-7944 Done in v1.1.4, current v1.1.3 | writer=release-manager | fix=x
DERIVE-MISMATCH PROJ-7848 jira=In Review, derived=To Do | writer=a | fix=b
UNOWNED PROJ-7848 In Review, no open PR | writer=a | fix=b
WORKER-COMMENT PROJ-7848 record hash 1 | writer=a | fix=b
UNOWNED PROJ-7588 In Progress, no open PR | writer=a | fix=b
WORKER-COMMENT PROJ-4862 the record's hash differs | writer=a | fix=b
sdrift=8:abcd1234
EOF
touch_at "$DRIFT" "$((NOW - 600))"

# shellcheck disable=SC2119,SC2120  # extra arguments are optional; most calls pass none
sum() { node "$SUM" --json --drift "$DRIFT" --mirror-dir "$MIR" --now "$NOW" "$@" 2>&1; }
jqv() { printf '%s' "$1" | jq -r "$2" 2>&1; }

out="$(sum)"
eq 'E12 three real rows count' "$(jqv "$out" '.counts.real')" 3
eq 'E12 four rows pair with the open checker ticket' "$(jqv "$out" '.counts.known')" 4
eq 'E12 one transient row is listed apart' "$(jqv "$out" '.counts.transient')" 1
eq 'E12 the real rows are the three hand closes' "$(jqv "$out" '[.real[].key] | sort | join(",")')" 'PROJ-6691,PROJ-7891,PROJ-7944'
eq 'E12 the known rows name their checker ticket' "$(jqv "$out" '[.known[].checker] | unique | join(",")')" 'PROJ-7980'
eq 'E12 the transient row is the unpaired WORKER-COMMENT' "$(jqv "$out" '.transient[0].key')" 'PROJ-4862'
eq 'E15 a fresh file is not stale' "$(jqv "$out" '.stale')" false
eq 'E15 a readable sdrift is not unknown' "$(jqv "$out" '.unknown')" false
eq 'E14 the saved run time is reported' "$(jqv "$out" '.file.writtenAt')" "$((NOW - 600))"

printf 'sdrift=0:00000000\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'E13 sdrift=0 counts nothing' "$(jqv "$out" '.counts.real + .counts.known + .counts.transient')" 0

printf 'HEALTH - jira: could not read | writer=- | fix=-\nsdrift=unknown\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'E15 sdrift=unknown is marked unknown' "$(jqv "$out" '.unknown')" true
printf 'sdrift=0:00000000\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 40000))"
out="$(sum)"
eq 'E15 a file older than one focus refresh is marked stale' "$(jqv "$out" '.stale')" true
out="$(node "$SUM" --json --drift "$WORK/absent.txt" --mirror-dir "$MIR" --now "$NOW" 2>&1)"
eq 'E15 an absent file reports exists=false' "$(jqv "$out" '.file.exists')" false

cat > "$DRIFT" <<'EOF'
UNOWNED PROJ-7588 In Progress, no open PR | writer=a | fix=b
UNOWNED PROJ-9001 a row new since the last run | writer=a | fix=b
DONE-WITH-OPEN-PR PROJ-7588 the same key under another class | writer=a | fix=b
sdrift=3:11111111
EOF
touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'E23 while the checker ticket is open the paired row is known' "$(jqv "$out" '[.known[].class] | join(",")')" 'UNOWNED'
eq 'K2 a row with no pairing counts at once' "$(jqv "$out" '[.real[].key] | sort | join(",")')" 'PROJ-7588,PROJ-9001'
mirror PROJ-7980 Done
out="$(sum)"
eq 'E23 once the checker ticket is Done the same row counts' "$(jqv "$out" '.counts.real')" 3
eq 'E23 and no row is listed as a known checker bug' "$(jqv "$out" '.counts.known')" 0
rm -f "$MIR/PROJ-7980.md"
out="$(sum)"
eq 'E23 an unreadable checker status counts the row (a drift is a bug until shown otherwise)' "$(jqv "$out" '.counts.real')" 3
mkdir "$MIR/PROJ-7980.md"
out="$(sum)"
eq 'E23 a checker mirror that cannot be read keeps the rows real instead of failing the summary' "$(jqv "$out" '.counts.real')" 3
rmdir "$MIR/PROJ-7980.md"
cp "$DRIFT" "$WORK/drift.keep"; cp "$KNOWN" "$WORK/known.keep"
printf 'UNOWNED PROJ-7588 x | writer=a | fix=b\nsdrift=1:aaaaaaaa\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
printf -- '---\nkey: "PROJ-7980"\nstatusCategory: ""\n---\n' > "$MIR/PROJ-7980.md"
out="$(sum)"
eq 'E23 an empty checker status is unreadable, so the row counts' "$(jqv "$out" '.counts.known')" 0
mirror PROJ-7980 Done
mirror PROJ-7981 "To Do"
printf 'PROJ-7981\tUNOWNED\tPROJ-7588\t2026-10-28T22:00:00Z\n' >> "$KNOWN"
out="$(sum)"
eq 'E23 a row paired with a Done checker and an open one stays a known bug' "$(jqv "$out" '[.known[].checker] | join(",")')" PROJ-7981
cp "$WORK/drift.keep" "$DRIFT"; cp "$WORK/known.keep" "$KNOWN"; touch_at "$DRIFT" "$((NOW - 600))"
mirror PROJ-7980 "To Do"

eq 'E21 no key reads single-user' "$(jqv "$out" '.mode')" single-user
eq 'E21 and says it is the default' "$(jqv "$out" '.modeSource')" default
printf 'HIMMEL_TRACKER_TEAM_MODE=on\n' > "$HIMMEL_CONFIG_DIR/himmel.conf"
out="$(sum)"
eq 'E21 the key on reads team' "$(jqv "$out" '.mode')" team
printf 'HIMMEL_TRACKER_TEAM_MODE=off\n' > "$HIMMEL_CONFIG_DIR/himmel.conf.local"
out="$(sum)"
eq 'E21 himmel.conf.local wins over himmel.conf' "$(jqv "$out" '.mode')" single-user
rm -f "$HIMMEL_CONFIG_DIR/himmel.conf" "$HIMMEL_CONFIG_DIR/himmel.conf.local"

JF="$WORK/jfx"; mkdir -p "$JF"
cat > "$WORK/jira" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$JF/calls"
case "\$1" in
    links) cat "$JF/links" ;;
    history) cat "$JF/history.json" ;;
    link) echo "linked \$2 \$3" ;;
    *) exit 2 ;;
esac
EOF
chmod +x "$WORK/jira"
export KBS_JIRA="$WORK/jira"
SLOG="$WORK/sync.log"
hist() {
    if [ "$1" = added ]; then
        printf '{"created":"%s","items":[{"field":"Link","fromString":null,"toString":"This work item relates to %s"}]}' "$3" "$2"
    else
        printf '{"created":"%s","items":[{"field":"Link","fromString":"This work item relates to %s","toString":null}]}' "$3" "$2"
    fi
}
reset_sync() {
    : > "$JF/calls"; : > "$SLOG"
    printf '# checker\tclass\tkey\tedited-at\n' > "$KNOWN"
    echo 'PROJ-7980: no issue links' > "$JF/links"
    echo '[]' > "$JF/history.json"
}
run_sync() { bash "$SYNC" --checker PROJ-7980 --tsv "$KNOWN" --log "$SLOG" 2>&1; }

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7588\t2026-10-29T10:00:00Z\n' >> "$KNOWN"
printf '[%s,%s]\n' "$(hist added PROJ-7588 2026-10-29T09:00:00.000+0000)" "$(hist removed PROJ-7588 2026-10-29T11:00:00.000+0000)" > "$JF/history.json"
run_sync > /dev/null
eq "E32 a pairing removed in Jira after the file row's edit is removed from the file" "$(grep -c PROJ-7588 "$KNOWN")" 0
has 'E32 the removal leaves one log line' "$(cat "$SLOG")" 'PROJ-7588'
lacks 'E32 and nothing is linked back' "$(cat "$JF/calls")" 'link PROJ-7980'

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7588\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
printf '[%s,%s]\n' "$(hist added PROJ-7588 2026-10-29T09:00:00.000+0000)" "$(hist removed PROJ-7588 2026-10-29T11:00:00.000+0000)" > "$JF/history.json"
run_sync > /dev/null
has 'E32 a file row newer than the Jira removal restores the link' "$(cat "$JF/calls")" 'link PROJ-7980 PROJ-7588 --type Relates'
eq 'E32 and stays in the file' "$(grep -c PROJ-7588 "$KNOWN")" 1
has 'E32 with one log line' "$(cat "$SLOG")" 'PROJ-7588'

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7588\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
run_sync > /dev/null
has 'a file row with no Jira history is linked' "$(cat "$JF/calls")" 'link PROJ-7980 PROJ-7588 --type Relates'

reset_sync
printf '99\tRelates\tinward=PROJ-7980\toutward=PROJ-7900\tPROJ-7980 relates to PROJ-7900\n' > "$JF/links"
printf '[%s]\n' "$(hist added PROJ-7900 2026-10-29T09:30:00.000+0000)" > "$JF/history.json"
run_sync > /dev/null
eq 'E32 a pair from Jira is written as class unset with its Jira edit time' "$(grep PROJ-7900 "$KNOWN")" "$(printf 'PROJ-7980\tunset\tPROJ-7900\t2026-10-29T09:30:00Z')"
has 'E32 and logged' "$(cat "$SLOG")" 'PROJ-7900'
printf 'UNOWNED PROJ-7900 x | writer=a | fix=b\nsdrift=1:22222222\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'E32 an unset pair still leaves the count' "$(jqv "$out" '.counts.known')" 1

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7900\t2026-10-29T09:30:00Z\n' >> "$KNOWN"
printf '99\tRelates\tinward=PROJ-7980\toutward=PROJ-7900\tPROJ-7980 relates to PROJ-7900\n' > "$JF/links"
printf '[%s]\n' "$(hist added PROJ-7900 2026-10-29T09:30:00.000+0000)" > "$JF/history.json"
run_sync > /dev/null
eq 'a pairing on both sides logs nothing' "$(wc -c < "$SLOG" | tr -d ' ')" 0
lacks 'a pairing on both sides links nothing' "$(cat "$JF/calls")" 'link PROJ-7980'

reset_sync
printf '5\tBlocks\tinward=PROJ-7980\toutward=PROJ-7000\tPROJ-7980 blocks PROJ-7000\n' > "$JF/links"
run_sync > /dev/null
eq 'a Blocks link is not read as a known-bug pairing' "$(grep -c PROJ-7000 "$KNOWN")" 0

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7848\t2026-10-29T12:00:00Z\nPROJ-7980\tWORKER-COMMENT\tPROJ-7848\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
run_sync > /dev/null
eq 'a key paired under two classes is linked in Jira once' "$(grep -c '^link PROJ-7980 PROJ-7848' "$JF/calls")" 1
eq 'and both file rows stay' "$(grep -c PROJ-7848 "$KNOWN")" 2

reset_sync
printf 'PROJ-7980\tUNOWNED\t--bogus\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
before_known="$(cat "$KNOWN")"
if run_sync > /dev/null; then pass 'a sync over a malformed key still exits 0'; else fail 'a sync over a malformed key exits non-zero'; fi
lacks 'a malformed key is not linked' "$(cat "$JF/calls")" '--bogus'
eq 'and the file is left exactly as it was' "$(cat "$KNOWN")" "$before_known"
reset_sync
printf 'PROJ-7980\tUNOWNED\tAPP2-123\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
run_sync > /dev/null
has 'a project key with a digit is linked' "$(cat "$JF/calls")" 'link PROJ-7980 APP2-123'

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7588\t2026-10-29T10:00:00Z\n' >> "$KNOWN"
printf '[%s,%s]\n' "$(hist removed PROJ-7588 2026-10-29T11:00:00.000+0000)" "$(hist added PROJ-7588 2026-10-29T09:00:00.000+0000)" > "$JF/history.json"
run_sync > /dev/null
eq 'a history listed newest first still reads the removal as the latest event' "$(grep -c PROJ-7588 "$KNOWN")" 0

printf 'UNOWNED PROJ-7588 x | writer=a | fix=b\nsdrift=garbage\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'E15 an sdrift trailer that is not count:signature is marked unknown' "$(jqv "$out" '.unknown')" true

printf '# checker\tclass\tkey\tedited-at\n' > "$KNOWN"
printf 'PROJ-7980\tUNOWNED\tPROJ-14\t2026-10-28T22:00:00Z\n' >> "$KNOWN"
mirror PROJ-7980 "To Do"
cat > "$DRIFT" <<'EOF'
UNOWNED PROJ-11 In Progress, no open PR and no live owner | writer=a | fix=b
UNOWNED PROJ-11 In Progress, no open PR and no live owner | writer=a | fix=b
AWAITING PROJ-12 parked on the chief | writer=a | fix=b | wait=chief
WORKER-STALE PROJ-13 the worker's last line is old | writer=a | fix=b
UNOWNED PROJ-14 In Progress, no open PR and no live owner | writer=a | fix=b
sdrift=5:abcd1234
EOF
touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'I6 unowned lists a repeated UNOWNED key once and leaves out AWAITING, WORKER-STALE and a known checker bug' "$(jqv "$out" '.unowned | join(",")')" 'PROJ-11'
cat > "$DRIFT" <<'EOF'
UNOWNED PROJ-30 x | writer=a | fix=b
UNOWNED PROJ-4 x | writer=a | fix=b
UNOWNED PROJ-30 x | writer=a | fix=b
sdrift=3:abcd1234
EOF
touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'I6 unowned is sorted and unique' "$(jqv "$out" '.unowned | join(",")')" 'PROJ-30,PROJ-4'
printf 'sdrift=0:00000000\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'I6 a drift file with no rows gives an empty unowned list' "$(jqv "$out" '.unowned | length')" 0
eq 'I6 and it is an array, not null' "$(jqv "$out" '.unowned | type')" array
printf 'UNOWNED PROJ-21 x | writer=a | fix=b\nUNOWNED PROJ-22 x | writer=a | fix=b\nsdrift=unknown\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'I6 an sdrift=unknown file still lists its UNOWNED keys' "$(jqv "$out" '.unowned | join(",")')" 'PROJ-21,PROJ-22'
eq 'I6 and has unknown true, so the feed reads partial' "$(jqv "$out" '.unknown')" true
out="$(node "$SUM" --json --drift "$WORK/absent.txt" --mirror-dir "$MIR" --now "$NOW" 2>&1)"
eq 'I6 an absent drift file gives an empty unowned list' "$(jqv "$out" '.unowned | length')" 0

reset_sync
printf 'PROJ-7980\tUNOWNED\tPROJ-7588\t2026-10-29T12:00:00Z\n' >> "$KNOWN"
printf '99\tRelates\tinward=PROJ-7980\toutward=PROJ-7900\tPROJ-7980 relates to PROJ-7900\n' > "$JF/links"
printf '[%s]\n' "$(hist added PROJ-7900 2026-10-29T09:30:00.000+0000)" > "$JF/history.json"
chmod 000 "$KNOWN"
if [ -r "$KNOWN" ]; then
    echo "SKIP: this user reads a mode-000 file, the unreadable-TSV case cannot be built"
else
    run_sync > /dev/null; rc=$?
    chmod 600 "$KNOWN"
    eq 'an unreadable known-bugs file makes the sync fail' "$([ "$rc" -ne 0 ] && echo failed || echo ran)" failed
    eq 'and its pairings are still there' "$(grep -c PROJ-7588 "$KNOWN")" 1
fi
chmod 600 "$KNOWN"

cat > "$DRIFT" <<'EOF'
CLOSE-OR-DISPATCH PROJ-9688 In Progress with no open PR, no live owner and no event since 2026-11-10T18:00:00Z (73 h); last PR #5155, owed: the timing row | writer=jira | fix=x
CLOSE-OR-DISPATCH PROJ-9687 In Progress with no open PR, no live owner and no event since 2026-11-11T12:00:00Z (80 h); last PR #5203, owed: S6 | writer=jira | fix=x
UNOWNED PROJ-9001 In Progress with no open PR and no live owner | writer=a | fix=b
sdrift=3:22222222
EOF
touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq '9561 a CLOSE-OR-DISPATCH row is real drift' "$(jqv "$out" '[.real[] | select(.class == "CLOSE-OR-DISPATCH")] | length')" 2
eq '9561 its keys land in their own sorted list' "$(jqv "$out" '.closeOrDispatch | join(",")')" 'PROJ-9687,PROJ-9688'
eq '9561 the stale feed keeps the key of a CLOSE-OR-DISPATCH row beside the UNOWNED one' "$(jqv "$out" '.unowned | join(",")')" 'PROJ-9001,PROJ-9687,PROJ-9688'
printf 'sdrift=0:00000000\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq '9561 control: a file with no such row has an empty list' "$(jqv "$out" '.closeOrDispatch | length')" 0
out="$(node "$SUM" --json --drift "$WORK/absent.txt" --mirror-dir "$MIR" --now "$NOW" 2>&1)"
eq '9561 control: an absent file has an empty list' "$(jqv "$out" '.closeOrDispatch | length')" 0

DL1='DELIVERED PROJ-9801 completes PR #1 merged 2026-11-08T10:00:00Z; proof: none | writer=jira | fix=x'
DL2='DELIVERED PROJ-9802 owed-closed PR #2 merged 2026-11-08T10:00:00Z; proof: none | writer=jira | fix=x'
DLH='HEALTH - delivered: 3 candidates not checked (cap 10 or budget), first keys: PROJ-9803 | writer=- | fix=x'
printf '%s\n%s\nUNOWNED PROJ-9001 In Progress, no open PR | writer=a | fix=b\nsdrift=3:11111111\n' "$DL1" "$DL2" > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'DS1 delivered lists the keys of the real DELIVERED rows, sorted' "$(jqv "$out" '.delivered | join(",")')" 'PROJ-9801,PROJ-9802'
eq 'DS1 a DELIVERED row is real drift' "$(jqv "$out" '[.real[] | select(.class == "DELIVERED")] | length')" 2
eq 'DS1 it does not enter the UNOWNED feed' "$(jqv "$out" '.unowned | join(",")')" 'PROJ-9001'
eq 'DS1 a complete class is not partial' "$(jqv "$out" '.deliveredPartial')" false
cp "$KNOWN" "$WORK/known.keep"
printf 'PROJ-7980\tDELIVERED\tPROJ-9801\t2026-10-28T22:00:00Z\n' >> "$KNOWN"
out="$(sum)"
eq 'DS1 a row paired in the known-checker-bugs file leaves the list' "$(jqv "$out" '.delivered | join(",")')" 'PROJ-9802'
printf '%s\n%s\n%s\nsdrift=3:22222222\n' "$DL1" "$DLH" 'HEALTH - merged-no-row: 2 merged PRs not checked | writer=- | fix=x' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'DS1 a HEALTH row of the delivered class makes only the delivered list partial' "$(jqv "$out" '.deliveredPartial')/$(jqv "$out" '.unknown')" true/false
printf '%s\nsdrift=1:33333333\n' 'HEALTH - merged-no-row: 2 merged PRs not checked | writer=- | fix=x' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
out="$(sum)"
eq 'DS1 control: another class'"'"'s HEALTH row leaves the delivered list complete' "$(jqv "$out" '.deliveredPartial')" false
cp "$WORK/known.keep" "$KNOWN"

RK="$WORK/rk"; mkdir -p "$RK/conf" "$RK/cache" "$RK/home/.himmel/state/jira-mirror/CONFKEY"
printf 'JIRA_PROJECT_KEY=CONFKEY\n' > "$RK/conf/himmel.conf"
: > "$RK/cache/.env"
printf -- '---\nkey: "PROJ-7980"\nstatus: "To Do"\nstatusCategory: "To Do"\n---\n' > "$RK/home/.himmel/state/jira-mirror/CONFKEY/PROJ-7980.md"
printf 'UNOWNED PROJ-7588 In Progress, no open PR | writer=a | fix=b\nsdrift=1:22222222\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
rk_sum() { HOME="$RK/home" HIMMEL_CONFIG_DIR="$RK/conf" HIMMELCTL_CACHE_DIR="$RK/cache" node "$SUM" --json --drift "$DRIFT" --now "$NOW" "$@" 2>&1; }
mirror PROJ-7980 Done
out="$(rk_sum)"
eq 'a himmel.conf key and no --mirror-dir reads the checker ticket from jira-mirror/<that key>' "$(jqv "$out" '.counts.known')" 1
out_moved="$(HOME="$RK/home" HIMMEL_CONFIG_DIR="$RK/conf" HIMMELCTL_CACHE_DIR="$RK/cache" node "$HERE/../drift-summary.mjs" --json --drift "$DRIFT" --now "$NOW" 2>&1)"
eq 'shared scripts/handover/drift-summary.mjs resolves jira-mirror via ../lib/jira-project.sh' "$(jqv "$out_moved" '.counts.known')" 1
out="$(rk_sum --mirror-dir "$MIR")"
eq '--mirror-dir still wins over the resolver' "$(jqv "$out" '.counts.known')" 0

CO="$WORK/checkout"; SH="$WORK/state-home"
mkdir -p "$CO/scripts/handover/chief-kit" "$SH"
cp -R "$HERE/../../lib" "$CO/scripts/lib"
cp "$SYNC" "$CO/scripts/handover/chief-kit/known-bugs-sync.sh"
cp "$HERE/../drift-summary.mjs" "$CO/scripts/handover/drift-summary.mjs"
cp "$SUM" "$CO/scripts/handover/chief-kit/drift-summary.mjs"
[ ! -f "$HERE/known-checker-bugs.tsv" ] || cp "$HERE/known-checker-bugs.tsv" "$CO/scripts/handover/chief-kit/"
co_git() { git -C "$CO" -c user.name=t -c user.email=t@example.invalid "$@"; }
co_git init -q && co_git add -A && co_git commit -qm fixture || fail 'the fixture checkout is created'
STATE_TSV="$SH/.himmel/state/known-checker-bugs.tsv"
co_sum() { env -u DRIFT_SUMMARY_KNOWN HOME="$SH" node "$CO/scripts/handover/chief-kit/drift-summary.mjs" --json --drift "$DRIFT" --mirror-dir "$MIR" --now "$NOW" "$@" 2>&1; }
printf 'UNOWNED PROJ-7900 x | writer=a | fix=b\nsdrift=1:44444444\n' > "$DRIFT"; touch_at "$DRIFT" "$((NOW - 60))"
mirror PROJ-7980 "To Do"
out="$(co_sum)"
eq 'a missing default known-bugs file reads as no rows' "$(jqv "$out" '"\(.counts.real)/\(.counts.known)"')" 1/0
reset_sync
printf '99\tRelates\tinward=PROJ-7980\toutward=PROJ-7900\tPROJ-7980 relates to PROJ-7900\n' > "$JF/links"
printf '[%s]\n' "$(hist added PROJ-7900 2026-10-29T09:30:00.000+0000)" > "$JF/history.json"
if HOME="$SH" bash "$CO/scripts/handover/chief-kit/known-bugs-sync.sh" --checker PROJ-7980 >/dev/null 2>&1; then pass 'a sync with no --tsv succeeds'; else fail 'a sync with no --tsv fails'; fi
eq 'a sync with no --tsv writes under HOME/.himmel/state' "$(grep -c PROJ-7900 "$STATE_TSV" 2>/dev/null)" 1
eq 'and leaves the checkout clean' "$(co_git status --porcelain || echo status-failed)" ''
out="$(env -u HOME bash "$CO/scripts/handover/chief-kit/known-bugs-sync.sh" --checker PROJ-7980 2>&1)"; rc=$?
eq 'a sync with no HOME and no --tsv exits 1' "$rc" 1
has 'and names the missing HOME' "$out" 'HOME is unset'
HOME="$SH" bash "$CO/scripts/handover/chief-kit/known-bugs-sync.sh" --checker PROJ-7980 --tsv '' >/dev/null 2>&1; rc=$?
eq 'an empty --tsv exits 1 and never falls back to the default file' "$rc" 1
out="$(co_sum)"
eq 'drift-summary reads the default state file' "$(jqv "$out" '.counts.known')" 1
printf '# none\n' > "$WORK/empty.tsv"
out="$(HOME="$SH" DRIFT_SUMMARY_KNOWN="$WORK/empty.tsv" node "$SUM" --json --drift "$DRIFT" --mirror-dir "$MIR" --now "$NOW" 2>&1)"
eq 'DRIFT_SUMMARY_KNOWN still overrides the default state file' "$(jqv "$out" '.counts.known')" 0
out="$(co_sum --known "$WORK/empty.tsv")"
eq '--known still overrides the default state file' "$(jqv "$out" '.counts.known')" 0
printf '%s\n' 'process.stdout.write("forwarded:" + process.argv.slice(2).join(" ") + "\n");' > "$CO/scripts/handover/drift-summary.mjs"
out="$(node "$CO/scripts/handover/chief-kit/drift-summary.mjs" --json --now 42 2>&1)"
eq 'chief-kit/drift-summary.mjs delegates args to ../drift-summary.mjs instead of keeping a copy' "$out" 'forwarded:--json --now 42'

if [ "$fails" -gt 0 ]; then printf '%s failure(s)\n' "$fails"; exit 1; fi
echo "all passed"
