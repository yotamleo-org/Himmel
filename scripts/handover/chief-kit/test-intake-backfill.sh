#!/usr/bin/env bash
# shellcheck disable=SC2059
# test-intake-backfill.sh: intake-backfill.sh proposes a version for every open ticket with no fixVersion, from its
# labels, priority, status and sector, and files nothing. Fixture: a small mirror and its versions file.
#
# Run: bash scripts/handover/chief-kit/test-intake-backfill.sh
set -u
KP=HIMMEL
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/intake-backfill.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/intake-backfill-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
M="$WORK/mirror/HIMMEL"; mkdir -p "$M"
mk() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "%s"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "%s"\nlabels: %s\nfixVersions: %s\nparent: null\nsector: "%s"\n---\n\n# HIMMEL-%s: t\n' \
        "$1" "$2" "${8:-x}" "$3" "$4" "$5" "$6" "$7" "$1" > "$M/HIMMEL-$1.md"
}
printf 'v0.9\ttrue\t2026-01-01\tfalse\nv1.0.1\tfalse\t\tfalse\nv1.2.0\tfalse\t\tfalse\nv1.3.0\tfalse\t\ttrue\nzz-throwaway\tfalse\t\tfalse\n' > "$WORK/mirror/HIMMEL.versions.tsv"
mk 701 Task "To Do" Medium '["operator-directed"]' '[]' "Ship loop"
mk 702 Bug "To Do" High '[]' '[]' "Ship loop"
mk 703 Task "To Do" Low '["scope-v1.2.0","backlog"]' '[]' "Billing"
mk 704 Task "In Progress" Low '[]' '[]' "Billing"
mk 705 Task "To Do" Medium '["backlog","residual-depth-1"]' '[]' "Ship loop"
mk 706 Task "To Do" High '["standalone"]' '[]' "Active sector"
mk 707 Task "To Do" Medium '[]' '["v1.0.1"]' "Active sector"
mk 715 Task "To Do" Medium '["standalone"]' '[]' "Active sector"
mk 708 Task "To Do" Medium '["standalone"]' '[]' "Quiet sector"
mk 709 Task "To Do" Medium '["operator-directed","proposed-v1.0.1"]' '[]' "Ship loop"
mk 710 Task "Done" Medium '["operator-directed"]' '[]' "Ship loop"
mk 711 Sub-task "To Do" Medium '["operator-directed"]' '[]' "Ship loop"
mk 712 Task "To Do" Medium '["operator-directed"]' '["v1.2.0"]' "Ship loop"
mk 713 Task "To Do" Medium '["operator-directed","scope-v0.9"]' '[]' "Ship loop"
mk 714 Task "To Do" Medium '["scope-v1.3.0"]' '[]' "Quiet sector"
before="$(cat "$M"/*.md | cksum)"
[ -n "$before" ] || fail "the mirror digest could not be taken"

out="$(bash "$SUT" --mirror "$M" 2>&1)"; rc=$?
check "the dry run exits 0" "0" "$rc"
has "an operator-directed ticket is proposed to the current version" "$out" "$(printf '%s\tv1.0.1\toperator-directed' "$KP-701")"
has "a High Bug is proposed to the current version" "$out" "$(printf '%s\tv1.0.1\thigh-bug' "$KP-702")"
has "a scope-<open version> label wins, even over the backlog label" "$out" "$(printf '%s\tv1.2.0\tscope-label' "$KP-703")"
has "an In Progress ticket is proposed to the current version" "$out" "$(printf '%s\tv1.0.1\tin-progress' "$KP-704")"
has "a residual-depth backlog ticket is proposed to the backlog" "$out" "$(printf '%s\tbacklog\tlow-label' "$KP-705")"
has "a High ticket in a sector with work in the current version is proposed to it" "$out" "$(printf '%s\tv1.0.1\tsector-active' "$KP-706")"
has "a Medium ticket in an active sector has no signal and is proposed to the backlog" "$out" "$(printf '%s\tbacklog\tno-signal' "$KP-715")"
has "a plain ticket in a quiet sector is proposed to the backlog" "$out" "$(printf '%s\tbacklog\tno-signal' "$KP-708")"
has "a scope label for a released version does not place the ticket there" "$out" "$(printf '%s\tv1.0.1\toperator-directed' "$KP-713")"
has "a scope label for an archived version does not place the ticket there" "$out" "$(printf '%s\tbacklog\tno-signal' "$KP-714")"
has "a proposed label is not proof that an INTAKE was queued" "$out" "$(printf '%s\tv1.0.1\tproposed-label' "$KP-709")"
lacks "a Done ticket is skipped" "$out" "$KP-710"
lacks "a Sub-task is skipped" "$out" "$KP-711"
lacks "a ticket already in a version is skipped" "$(printf '%s\n' "$out" | grep -v '^#')" "$KP-712"
has "the total and the skipped proposals are counted" "$out" "# counts total=11 already-proposed-skipped=0 current=v1.0.1"
has "the counts by proposed version" "$out" "# counts by proposed: backlog=4 v1.0.1=6 v1.2.0=1"
has "the counts by basis" "$out" "# counts by basis: high-bug=1 in-progress=1 low-label=1 no-signal=3 operator-directed=2 proposed-label=1 scope-label=1 sector-active=1"
lacks "without --commands no command is printed" "$out" "jira release request"
check "the dry run writes nothing to the mirror" "$before" "$(cat "$M"/*.md | cksum)"

rc=0; cmds="$(bash "$SUT" --mirror "$M" --commands --release R-fixture 2>&1)" || rc=$?
check "--commands exits 0" "0" "$rc"
has "commands warn that ruled BACKLOG keys can reappear" "$cmds" 'already-ruled BACKLOG key can reappear'
has "commands require history review before execution" "$cmds" 'review release request/ruling history before running'
has "--commands prints the label command" "$cmds" "jira edit $KP-701 --add-labels proposed-v1.0.1"
has "--commands prints the INTAKE request for the proposed version" "$cmds" 'jira release request R-fixture --verb INTAKE --key '"$KP"'-703 --to v1.2.0 --why "backfill: scope-label"'
has "--commands prints a backlog proposal too" "$cmds" "jira edit $KP-708 --add-labels proposed-backlog"

H="$WORK/home"; C="$WORK/conf"; K="$WORK/cache"
mkdir -p "$C" "$K" "$H/.himmel/state/jira-mirror"; : > "$K/.env"
res() { env -u NEXT_DISPATCH_MIRROR -u HIMMEL_JIRA_MIRROR -u JIRA_PROJECT_KEY HOME="$H" HIMMEL_CONFIG_DIR="$C" HIMMELCTL_CACHE_DIR="$K" "$@"; }
want="# counts total=11 already-proposed-skipped=0 current=v1.0.1"
JM="$H/.himmel/state/jira-mirror"
cp -R "$M" "$JM/ACME"; cp "$WORK/mirror/HIMMEL.versions.tsv" "$JM/ACME.versions.tsv"
has "default dir: JIRA_PROJECT_KEY=ACME reads jira-mirror/ACME" "$(res JIRA_PROJECT_KEY=ACME bash "$SUT" 2>&1)" "$want"
has "NEXT_DISPATCH_MIRROR still wins over the resolver default" "$(res JIRA_PROJECT_KEY=ACME NEXT_DISPATCH_MIRROR="$WORK/none" bash "$SUT" 2>&1)" "no mirror directory at $WORK/none"
rm -rf "$JM/ACME" "$JM/ACME.versions.tsv"
cp -R "$M" "$JM/HIMMEL"; cp "$WORK/mirror/HIMMEL.versions.tsv" "$JM/HIMMEL.versions.tsv"
has "control: no key set still reads jira-mirror/HIMMEL" "$(res bash "$SUT" 2>&1)" "$want"

rc=0; bash "$SUT" --bogus >/dev/null 2>&1 || rc=$?
check "an unknown flag exits 2" "2" "$rc"
rc=0; bash "$SUT" --mirror "$WORK/none" >/dev/null 2>&1 || rc=$?
check "a missing mirror exits 1" "1" "$rc"
empty="$WORK/empty/HIMMEL"; mkdir -p "$empty"
rc=0; nover="$(bash "$SUT" --mirror "$empty" 2>&1)" || rc=$?
check "a mirror with no versions file exits 1 rather than proposing everything to the backlog" "1" "$rc"
has "and says the versions file could not be read" "$nover" "intake-backfill: cannot read"
: > "$WORK/empty/HIMMEL.versions.tsv"
has "an empty mirror with a versions file counts zero" "$(bash "$SUT" --mirror "$empty" 2>&1)" "# counts total=0 already-proposed-skipped=0 current=none"

sp="$WORK/sp/HIMMEL"; mkdir -p "$sp"; M_SAVE="$M"; M="$sp"
mk 801 Task "To Do" Medium '["operator-directed"]' '[]' "Ship loop"
M="$M_SAVE"
printf 'v1.2 beta\tfalse\t\tfalse\n' > "$WORK/sp/HIMMEL.versions.tsv"
spc="$(bash "$SUT" --mirror "$sp" --commands --release R-fixture 2>&1)"
has "a version name with a space is quoted in the label command" "$spc" "jira edit $KP-801 --add-labels 'proposed-v1.2 beta'"
has "a version name with a space is quoted in the INTAKE request" "$spc" "jira release request R-fixture --verb INTAKE --key $KP-801 --to 'v1.2 beta'"

ur="$WORK/ur/HIMMEL"; mkdir -p "$ur"; cp "$sp"/*.md "$ur"/; cp "$WORK/sp/HIMMEL.versions.tsv" "$WORK/ur/HIMMEL.versions.tsv"
ln -s "$WORK/ur/gone" "$ur/$KP-802.md"
rc=0; urout="$(bash "$SUT" --mirror "$ur" 2>&1)" || rc=$?
check "an unreadable ticket file exits 1 rather than yielding a short plan" "1" "$rc"
has "and names the file" "$urout" "intake-backfill: cannot read"

printf -- '---\nkey: "'"$KP"'-803"\ntype: "Task"\nstatusCategory: "To Do"\nlabels: [broken\nfixVersions: []\n---\n' > "$ur/$KP-803.md"
rm -f "$ur/$KP-802.md"
rc=0; bash "$SUT" --mirror "$ur" >/dev/null 2>&1 || rc=$?
check "a ticket with unparseable labels exits 1 rather than dropping out of the plan" "1" "$rc"

nov="$WORK/nov/HIMMEL"; mkdir -p "$nov"; cp "$sp"/*.md "$nov"/
printf 'v0.9\ttrue\t2026-01-01\tfalse\n' > "$WORK/nov/HIMMEL.versions.tsv"
rc=0; novout="$(bash "$SUT" --mirror "$nov" --commands --release R-fixture 2>&1)" || rc=$?
check "--commands with no open version exits 1" "1" "$rc"
lacks "and prints no <release> placeholder command" "$novout" "<release>"
check "the plan alone still works with no open version" "0" "$(bash "$SUT" --mirror "$nov" >/dev/null 2>&1; echo $?)"

bad="$WORK/bad/HIMMEL"; mkdir -p "$bad"; cp "$sp"/*.md "$bad"/
printf 'v1.0.1\tgarbage\t\tfalse\n' > "$WORK/bad/HIMMEL.versions.tsv"
rc=0; badout="$(bash "$SUT" --mirror "$bad" --commands --release R-fixture 2>&1)" || rc=$?
check "a versions row with a non-boolean released column exits 1" "1" "$rc"
has "and names the malformed row" "$badout" "malformed"
printf 'v1.0.1\tfalse\t\tmaybe\n' > "$WORK/bad/HIMMEL.versions.tsv"
rc=0; bash "$SUT" --mirror "$bad" >/dev/null 2>&1 || rc=$?
check "a versions row with a non-boolean archived column exits 1" "1" "$rc"
printf 'v1.0.1\n' > "$WORK/bad/HIMMEL.versions.tsv"
rc=0; bash "$SUT" --mirror "$bad" >/dev/null 2>&1 || rc=$?
check "a versions row with too few columns exits 1" "1" "$rc"

rc=0; missing_release="$(bash "$SUT" --mirror "$M" --commands 2>&1)" || rc=$?
check "commands require the chief's explicit declared release" "1" "$rc"
lacks "no requests are printed without a release" "$missing_release" "jira release request"
bulk="$WORK/bulk/HIMMEL"; mkdir -p "$bulk"; M="$bulk"
printf 'v1.0.1\tfalse\t\tfalse\n' > "$WORK/bulk/HIMMEL.versions.tsv"
for n in $(seq 1 102); do
    if [ "$n" -le 41 ]; then labels='["proposed-v1.0.1"]'; else labels='["residual-depth-1"]'; fi
    mk "$((900 + n))" Task "To Do" Medium "$labels" '[]' "Ship loop"
done
all="$(bash "$SUT" --mirror "$bulk")"
has "all 102 unplaced keys remain candidates" "$all" '# counts total=102'
b1="$(bash "$SUT" --mirror "$bulk" --commands --release R-fixture --batch 1)"
b6="$(bash "$SUT" --mirror "$bulk" --commands --release R-fixture --batch 6)"
check "first batch prints only 20 requests" "20" "$(printf '%s\n' "$b1" | grep -c '^jira release request ')"
check "last batch prints the remaining two" "2" "$(printf '%s\n' "$b6" | grep -c '^jira release request ')"
has "proposed-only key gets a reasoned request" "$b1" ''"$KP"'-901 --to v1.0.1 --why "backfill: proposed-label"'
has "residual gets a reasoned backlog request" "$b6" ''"$KP"'-1002 --to backlog --why "backfill: low-label"'
lacks "batches never bypass RM admission" "$b1$b6" '--chief-override'

U="$WORK/un/HIMMEL"; mkdir -p "$U"
mku() {
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\npriority: "%s"\nlabels: %s\nfixVersions: %s\nparent: null\ncreated: "%sT10:00:00.000+0100"\nsector: "Ship loop"\n---\n\n# HIMMEL-%s: t\n' "$1" "${6:-To Do}" "${7:-To Do}" "$2" "$3" "$4" "$5" "$1" > "$U/HIMMEL-$1.md"
}
mku 1001 Medium '[]' '["v1.1.3"]' 2026-11-01
mku 1002 Medium '["backlog"]' '[]' 2026-11-24
mku 1003 Medium '[]' '[]' 2026-11-24
mku 1004 Medium '["fu-class"]' '[]' 2026-11-24
mku 1005 Medium '[]' '[]' 2026-11-24
mku 1006 Medium '[]' '[]' 2026-11-01
mku 1007 Medium '["backlog"]' '["v1.1.3"]' 2026-11-24
mku 1008 High '[]' '["v1.1.4"]' 2026-11-24
printf 'v1.1.4\tfalse\t\tfalse\nv1.1.3\tfalse\t\tfalse\n' > "$WORK/un/HIMMEL.versions.tsv"
printf '{"status":"OK","current":"v1.1.3","versions":["v1.1.3","v1.1.4"],"requests":{"open":[],"claimed":[],"oldest_open":null,"pending_keys":["%s-1003","%s-1004"]}}\n' "$KP" "$KP" > "$WORK/un/state.json"
ubefore="$(cat "$U"/*.md | cksum)"
rc=0; uout="$(bash "$SUT" --mirror "$U" --unplaced --state "$WORK/un/state.json" --since 2026-11-23 2>&1)" || rc=$?
check "--unplaced exits 0 at any count" "0" "$rc"
check "--unplaced prints the new count first" "1" "$(printf '%s\n' "$uout" | sed -n 1p)"
has "--unplaced counts the two pending keys" "$uout" "pending=2"
has "--unplaced counts the legacy unplaced ticket" "$uout" "legacy=1"
has "--unplaced counts the versioned backlog-labelled ticket as a stale label" "$uout" "stale-label=1"
has "--unplaced counts serious-later by the declared order, not the dated one" "$uout" "serious-later=1"
check "--unplaced writes nothing to the mirror" "$ubefore" "$(cat "$U"/*.md | cksum)"
ulist="$(bash "$SUT" --mirror "$U" --unplaced --list --state "$WORK/un/state.json" --since 2026-11-23 2>&1)"
has "--list names the new ticket" "$ulist" "$(printf '%s\t%s' "$KP-1005" new)"
has "--list names the legacy ticket" "$ulist" "$(printf '%s\t%s' "$KP-1006" legacy)"
has "--list names a pending ticket" "$ulist" "$(printf '%s\t%s' "$KP-1004" pending)"
has "--list names the stale-label ticket" "$ulist" "$(printf '%s\t%s' "$KP-1007" stale-label)"
has "--list names the serious-later ticket" "$ulist" "$(printf '%s\t%s' "$KP-1008" serious-later)"
lacks "--list leaves out a placed ticket" "$ulist" "$KP-1001"
lacks "--list leaves out a backlog-labelled ticket" "$ulist" "$KP-1002"
rc=0; bash "$SUT" --mirror "$U" --unplaced --state "$WORK/none.json" >/dev/null 2>&1 || rc=$?
check "--unplaced with an unreadable state exits 1" "1" "$rc"
rc=0; bash "$SUT" --mirror "$U" --unplaced --state "$WORK/un/state.json" --since 2026-11-23 --since-door >/dev/null 2>&1 || rc=$?
check "--since and --since-door together exit 2" "2" "$rc"

G="$WORK/git"; mkdir -p "$G/scripts/jira/src/release"
git -C "$G" init -q . && git -C "$G" config user.email t@t && git -C "$G" config user.name t
: > "$G/scripts/jira/src/release/door.ts"; git -C "$G" add -A
GIT_AUTHOR_DATE="2026-11-23T12:00:00" GIT_COMMITTER_DATE="2026-11-23T12:00:00" git -C "$G" commit -q -m door
sdout="$(HIMMEL_DOOR_REPO="$G" bash "$SUT" --mirror "$U" --unplaced --state "$WORK/un/state.json" --since-door 2>&1)"
check "--since-door takes the date from the git history" "1" "$(printf '%s\n' "$sdout" | sed -n 1p)"
G0="$WORK/git0"; mkdir -p "$G0"; git -C "$G0" init -q .
sd0="$(HIMMEL_DOOR_REPO="$G0" bash "$SUT" --mirror "$U" --unplaced --state "$WORK/un/state.json" --since-door 2>&1)"
check "--since-door with no adding commit counts no new ticket" "0" "$(printf '%s\n' "$sd0" | sed -n 1p)"
has "and puts the unplaced tickets under legacy" "$sd0" "legacy=2"

U_SAVE="$U"; U="$WORK/un13091/HIMMEL"; mkdir -p "$U"
mku 1101 Medium '[]' '[]' 2026-11-24 Backlog
mku 1102 Medium '["backlog"]' '[]' 2026-11-24 "In Progress" "In Progress"
mku 1103 Medium '[]' '["v1.1.3"]' 2026-11-24 Backlog
cp "$WORK/un/HIMMEL.versions.tsv" "$WORK/un13091/HIMMEL.versions.tsv"
printf '{"status":"OK","current":"v1.1.3","versions":["v1.1.3","v1.1.4"],"requests":{"open":[],"claimed":[],"oldest_open":null,"pending_keys":[]}}\n' > "$WORK/un13091/state.json"
blist="$(bash "$SUT" --mirror "$U" --unplaced --list --state "$WORK/un13091/state.json" --since 2026-11-23 2>&1)"
U="$U_SAVE"
lacks "13091: a versionless ticket in status Backlog is not unplaced" "$blist" "$KP-1101"
has "13091: a versionless In Progress ticket with the backlog label is unplaced" "$blist" "$(printf '%s\t%s' "$KP-1102" new)"
has "13091: a versioned ticket in status Backlog is a stale label" "$blist" "$(printf '%s\t%s' "$KP-1103" stale-label)"

M_SAVE="$M"; M="$WORK/bl/HIMMEL"; mkdir -p "$M"
mk 901 Task "To Do" Medium '[]' '["v1.0.1"]' "Active sector"
mk 902 Task "To Do" High '[]' '[]' "Active sector" Backlog
printf 'v1.0.1\tfalse\t\tfalse\n' > "$WORK/bl/HIMMEL.versions.tsv"
blout="$(bash "$SUT" --mirror "$M" 2>&1)"
M="$M_SAVE"
has "13091: a High ticket in status Backlog gets basis low-label, not sector-active" "$blout" "$(printf '%s\tbacklog\tlow-label' "$KP-902")"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
