#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines, as in test-brief-lint.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${NEXT_DISPATCH:-$HERE/next-dispatchable.sh}"
KP=HIMMEL
HOLDS_PY="$HERE/holds.py"
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || exit 1
git_env_scrub
WORK=$1
if [[ "$HOME" != "$WORK/home" || "${HANDOVER_DIR:-}" != "$WORK/h" || ! -O "$WORK" || -L "$WORK" ]]; then
    echo "expected the private next-dispatchable suite directory" >&2
    exit 1
fi
export PRS_TSV="$WORK/prs.tsv" MERGED_TSV="$WORK/merged.tsv"
for fixture_tsv in "$PRS_TSV" "$MERGED_TSV"; do
    if [[ ! -f "$fixture_tsv" || ! -O "$fixture_tsv" || -L "$fixture_tsv" ]]; then
        echo "expected a regular TSV owned by the suite user: $fixture_tsv" >&2
        exit 1
    fi
done
fixture_mirror="$WORK/jira-mirror/$KP"
REAL_HOME=$2
fails=$3
M=$4
M5=$5
WORKER=$6
# shellcheck source=scripts/handover/chief-kit/testlib-next-dispatchable-fixtures.sh
. "$HERE/testlib-next-dispatchable-fixtures.sh" || exit 1

TAB=$'\t'
export HIMMEL_CONFIG_DIR="$WORK/no-conf"
cat > "$WORK/classify-s" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do
    case "$k" in
        HIMMEL-841) printf '%s\tCLOUD-OK\tstub\n' "$k" ;;
        HIMMEL-842) printf '%s\tHOOK-BYPASS\tstub\n' "$k" ;;
        HIMMEL-845) printf '%s\tBLOCKED\tstub\n' "$k" ;;
        *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;;
    esac
done
EOF
chmod +x "$WORK/classify-s"
APP='Edit scripts/config-ui/app.js please.'

newmir ui
mk HIMMEL-801 "To Do" High '[]' '["v1.0.1"]' '[]' "ui one" "$APP"
mk HIMMEL-802 "To Do" High '[]' '["v1.0.1"]' '[]' "ui two" "$APP"
mk HIMMEL-803 "To Do" High '[]' '["v1.0.1"]' '[]' "ui three" "$APP"
UI="$M"
on="$(runs "$UI" 1 --dispositions --why)"
has "(8349) three tickets sharing app.js list as one SERIES LOCAL row" "$on" "SERIES${TAB}LOCAL${TAB}HIMMEL-801,HIMMEL-802,HIMMEL-803${TAB}High${TAB}v1.0.1${TAB}files=scripts/config-ui/app.js"
lacks "(8349) a series member has no ordinary row" "$on" "LOCAL${TAB}HIMMEL-802${TAB}"
lacks "(8349) the head has no ordinary row either" "$on" "LOCAL${TAB}HIMMEL-801${TAB}"
lacks "(8349) a series member is not dropped as a collision" "$on" "held by listed"
tp="$(runs "$UI" 1 --top 1)"
has "(8349) a full list still lets the colliding tickets join the series" "$tp" "SERIES${TAB}LOCAL${TAB}HIMMEL-801,HIMMEL-802,HIMMEL-803${TAB}"
pp="$(runs "$UI" 1 --priority-pool-only --owners "$KP-999" --top 5)"
has "(8349) --priority-pool-only lists the series row too" "$pp" "SERIES${TAB}LOCAL${TAB}HIMMEL-801,HIMMEL-802,HIMMEL-803${TAB}"
has "(8349) the drop line counts the series members as listed" "$on" "# dropped from v1.0.1: 0 of 3 To Do"
has "(8349) --dispositions says listed SERIES for a member" "$on" "# disposition HIMMEL-803 listed SERIES HIMMEL-801"
[ "$(printf '%s\n' "$on" | grep -c "^SERIES")" = 1 ] && pass "(8349) exactly one SERIES row" || fail "(8349) SERIES row count is not 1"

off="$(runs "$UI" 0 --dispositions --why)" || exit 1
NEXT_DISPATCH_MIRROR="$UI" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" require_ok dflt bash "$SUT" --classify --dispositions --why || exit 1
dflt=$RESULT_OUT
[ "$off" = "$dflt" ] && pass "(8349) flag off equals the default output" || fail "(8349) flag 0 differs from the default"
lacks "(8349) flag off prints no SERIES row" "$off" "SERIES"
has "(8349) flag off lists the head alone" "$off" "LOCAL${TAB}HIMMEL-801${TAB}"
has "(8349) flag off prints the second as an overlap with the head" "$off" "# overlap HIMMEL-802 scripts/config-ui/app.js with listed HIMMEL-801"
has "(8349) flag off prints the third as an overlap with the head" "$off" "# overlap HIMMEL-803 scripts/config-ui/app.js with listed HIMMEL-801"

newmir cap
for n in 811 812 813 814 815; do mk "HIMMEL-$n" "To Do" High '[]' '["v1.0.1"]' '[]' "cap $n" "Edit scripts/lib/cap.sh now."; done
cp_="$(runs "$M" 1 --why)"
has "(8349) a series stops at 4 items" "$cp_" "SERIES${TAB}LOCAL${TAB}HIMMEL-811,HIMMEL-812,HIMMEL-813,HIMMEL-814${TAB}"
has "(8349) the fifth sharing ticket is listed with an overlap line" "$cp_" "# overlap HIMMEL-815 scripts/lib/cap.sh with "

newmir two
mk HIMMEL-821 "To Do" High '[]' '["v1.0.1"]' '[]' "x one" "Edit scripts/lib/x.sh now."
mk HIMMEL-822 "To Do" High '[]' '["v1.0.1"]' '[]' "x two" "Edit scripts/lib/x.sh now."
mk HIMMEL-823 "To Do" High '[]' '["v1.0.1"]' '[]' "y one" "Edit scripts/lib/y.sh now."
mk HIMMEL-824 "To Do" High '[]' '["v1.0.1"]' '[]' "y two" "Edit scripts/lib/y.sh now."
mk HIMMEL-825 "To Do" High '[]' '["v1.0.1"]' '[]' "both" "Edit scripts/lib/x.sh and scripts/lib/y.sh now."
tw="$(runs "$M" 1 --why)"
has "(8349) two independent series each get a row" "$tw" "SERIES${TAB}LOCAL${TAB}HIMMEL-821,HIMMEL-822${TAB}"
has "(8349) the second series row" "$tw" "SERIES${TAB}LOCAL${TAB}HIMMEL-823,HIMMEL-824${TAB}"
has "(8349) a candidate sharing a file with two series prints an overlap" "$tw" "# overlap HIMMEL-825 "
lacks "(8349) a candidate colliding with two series joins neither" "$tw" "HIMMEL-821,HIMMEL-822,HIMMEL-825"

newmir ver
mk HIMMEL-831 "To Do" High '[]' '["v1.0.1"]' '[]' "now" "Edit scripts/lib/z.sh now."
mk HIMMEL-832 "To Do" High '[]' '["v1.0.2"]' '[]' "later" "Edit scripts/lib/z.sh now."
vr="$(runs "$M" 1 --why)"
lacks "(8349) a later-version ticket does not join" "$vr" "SERIES"
has "(8349) a later-version ticket lists on its own row" "$vr" "HIMMEL-832${TAB}"
has "(8349) the earlier-version ticket lists alone" "$vr" "LOCAL${TAB}HIMMEL-831${TAB}"

newmir lane
mk HIMMEL-841 "To Do" High '[]' '["v1.0.1"]' '[]' "cloud head" "Edit scripts/lib/h.sh now."
mk HIMMEL-842 "To Do" High '[]' '["v1.0.1"]' '[]' "hook member" "Edit scripts/lib/h.sh now."
mk HIMMEL-843 "To Do" High '[]' '["v1.0.1"]' '[]' "local member" "Edit scripts/lib/h.sh now."
mk HIMMEL-845 "To Do" High '[]' '["v1.0.1"]' '[]' "blocked member" "Edit scripts/lib/h.sh now."
ln_="$(runs "$M" 1 --why)"
has "(8349) a CLOUD head with other members is a LOCAL series, hook when a member needs it" "$ln_" "SERIES${TAB}LOCAL${TAB}HIMMEL-841,HIMMEL-842,HIMMEL-843${TAB}High${TAB}v1.0.1${TAB}files=scripts/lib/h.sh${TAB}hook"
lacks "(8349) a BLOCKED ticket is never in a series" "$ln_" "HIMMEL-845,"
lacks "(8349) a BLOCKED ticket is not a member" "$ln_" ",HIMMEL-845"
has "(8349) a BLOCKED ticket drops on its classification" "$ln_" "# drop HIMMEL-845 classification BLOCKED"
nc_="$(runs "$M" 1 --no-classify)"
has "(8349) unclassified members keep the LOCAL? lane" "$nc_" "SERIES${TAB}LOCAL?${TAB}HIMMEL-841,HIMMEL-842,HIMMEL-843,HIMMEL-845${TAB}"

newmir late
mk HIMMEL-861 "To Do" High '[]' '["v1.0.1"]' '[]' "head on x" "Edit scripts/lib/x.sh now."
mk HIMMEL-862 "To Do" High '[]' '["v1.0.1"]' '[]' "on y only" "Edit scripts/lib/y.sh now."
mk HIMMEL-863 "To Do" High '[]' '["v1.0.1"]' '[]' "bridges x and y" "Edit scripts/lib/x.sh and scripts/lib/y.sh now."
lt="$(runs "$M" 1 --top 1)"
has "(8349) a join that widens the series lets a later ticket join it" "$lt" "SERIES${TAB}LOCAL${TAB}HIMMEL-861,HIMMEL-863,HIMMEL-862${TAB}"

newmir stk
mk HIMMEL-851 "To Do" High '[]' '["v1.0.1"]' '[]' "wants app.js" "$APP"
mk HIMMEL-852 "To Do" High '[]' '["v1.0.1"]' '[]' "wants app.js and an open PR file" "Edit scripts/config-ui/app.js and scripts/lib/pr-held.sh."
mk HIMMEL-853 "To Do" High '[]' '["v1.0.1"]' '[]' "free ticket" "Edit scripts/lib/free-s.sh."
SM="$M"
mkdoc "$WORK/HIMMEL-790-N5-series.md" 2 ""
mkfleet "$WORK/fleet-s.json" "N5:$WORK/HIMMEL-790-N5-series.md"
st="$(runs "$SM" 1 --workers-from "$WORK/fleet-s.json" --why)"
has "(8349) a candidate colliding only with a live series worker is STACKABLE" "$st" "STACKABLE HIMMEL-851 $WORK/HIMMEL-790-N5-series.md"
lacks "(8349) a STACKABLE candidate has no dispatch row" "$st" "LOCAL${TAB}HIMMEL-851${TAB}"
lacks "(8349) a STACKABLE candidate is not told as an ordinary collision" "$st" "# drop HIMMEL-851 collision"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N5\\u0007"}]}\n' "$WORK/$KP-790-N5-series.md" > "$WORK/fleet-sc.json"
has "10557 R8: a series worker whose label carries a control character is still STACKABLE" "$(runs "$SM" 1 --workers-from "$WORK/fleet-sc.json")" "STACKABLE HIMMEL-851 $WORK/HIMMEL-790-N5-series.md"
has "(8349) a free ticket still lists beside a series worker" "$st" "LOCAL${TAB}HIMMEL-853${TAB}"
has "(8349) a candidate also named by an open PR prints an overlap" "$st" "# overlap HIMMEL-852 "
lacks "(8349) a candidate also held by an open PR is not STACKABLE" "$st" "STACKABLE HIMMEL-852"
stoff="$(runs "$SM" 0 --workers-from "$WORK/fleet-s.json" --why)"
lacks "(8349) flag off prints no STACKABLE row" "$stoff" "STACKABLE"
has "(8349) flag off prints the overlap with the live worker" "$stoff" "# overlap HIMMEL-851 scripts/config-ui/app.js with live worker N5"

M="$SM"; mk HIMMEL-845 "To Do" High '[]' '["v1.0.1"]' '[]' "blocked wants app.js" "$APP"
sb="$(runs "$SM" 1 --workers-from "$WORK/fleet-s.json" --why)"
lacks "(8349) a BLOCKED candidate is not offered as STACKABLE" "$sb" "STACKABLE HIMMEL-845"
has "(8349) a BLOCKED candidate drops on its classification" "$sb" "# drop HIMMEL-845 classification BLOCKED"
has "(8349) the classifiable candidate is still offered" "$sb" "STACKABLE HIMMEL-851 $WORK/HIMMEL-790-N5-series.md"

printf '# live\n> **Series:**\n> **Writes:** scripts/config-ui/app.js\n' > "$WORK/HIMMEL-794-N9-empty.md"
mkfleet "$WORK/fleet-empty.json" "N9:$WORK/HIMMEL-794-N9-empty.md"
se="$(runs "$SM" 1 --workers-from "$WORK/fleet-empty.json" --why)"
lacks "(8349) a Series block with no parseable item offers no STACKABLE room" "$se" "STACKABLE"
has "(8349) an unreadable-count series worker still overlaps the file" "$se" "# overlap HIMMEL-851 scripts/config-ui/app.js with live worker N9"
sr="$(runs "$SM" 1 --workers-from "$WORK/fleet-s.json" --priority-pool-only --resume-only)"
lacks "(8349) --priority-pool-only --resume-only lists no STACKABLE row" "$sr" "STACKABLE"

mkdoc "$WORK/HIMMEL-791-N6-plain.md" 0 ""
mkfleet "$WORK/fleet-plain.json" "N6:$WORK/HIMMEL-791-N6-plain.md"
sp="$(runs "$SM" 1 --workers-from "$WORK/fleet-plain.json" --why)"
lacks "(8349) a collision with a non-series live worker is not STACKABLE" "$sp" "STACKABLE"
has "(8349) a non-series live worker prints an overlap" "$sp" "# overlap HIMMEL-851 scripts/config-ui/app.js with live worker N6"

mkdoc "$WORK/HIMMEL-792-N7-full.md" 4 ""
mkfleet "$WORK/fleet-full.json" "N7:$WORK/HIMMEL-792-N7-full.md"
sf="$(runs "$SM" 1 --workers-from "$WORK/fleet-full.json" --why)"
lacks "(8349) a full (4/4) series worker takes no STACKABLE" "$sf" "STACKABLE"
has "(8349) a full series worker still overlaps the file" "$sf" "# overlap HIMMEL-851 scripts/config-ui/app.js with live worker N7"

mkdoc "$WORK/HIMMEL-793-N8-two.md" 0 ""
mkfleet "$WORK/fleet-two.json" "N5:$WORK/HIMMEL-790-N5-series.md" "N8:$WORK/HIMMEL-793-N8-two.md"
s2="$(runs "$SM" 1 --workers-from "$WORK/fleet-two.json" --why)"
lacks "(8349) a collision with a series worker and another worker is not STACKABLE" "$s2" "STACKABLE"

M8="$WORK/m8436/HIMMEL"; mkdir -p "$M8" "$WORK/chain8436" "$WORK/other8436"
M_SAVE="$M"; M="$M8"
mk HIMMEL-53 "In Progress" High '[]' '["v1.0.1"]' '[]' "started by chief A's worker" "Edit scripts/lib/r4.sh only."
mk HIMMEL-56 "To Do" Highest '[]' '["v1.0.1"]' '[]' "armed by chief A, not started" "Edit scripts/lib/r7.sh only."
mk HIMMEL-57 "To Do" High '[]' '["v1.0.1"]' '[]' "free of any worker" "Edit scripts/lib/r8.sh only."
M="$M_SAVE"
C8="$WORK/chain8436"
W53="$C8/HIMMEL-53-N9-started-2026-10-31.md"; W56="$C8/HIMMEL-56-N10-armed-2026-10-31.md"
printf '# live\n> **Writes:** scripts/lib/r4.sh\n- 10:00 LIVE - started\n' > "$W53"
printf '# live\n> **Writes:** scripts/lib/r7.sh\n' > "$W56"
mkfleet "$C8/HIMMEL-nextleg-2026-10-31MA-roadmap-chief.fleet.json" "N9:$W53" "N10:$W56"
mkfleet "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json"
run8() {
    local man="$1"; shift
    NEXT_DISPATCH_MIRROR="$M8" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --no-classify --workers-from "$man" "$@" 2>/dev/null
}
a8r="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MA-roadmap-chief.fleet.json" --resume-only)"
b8r="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --resume-only)"
a8f="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MA-roadmap-chief.fleet.json" --top 20)"
b8f="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20)"
lacks "(8436) the arming chief is not offered its own worker's In Progress ticket" "$a8r" "RESUME${TAB}HIMMEL-53${TAB}"
lacks "(8436) the other chief on the chain is not offered RESUME for a ticket a chief-A worker holds" "$b8r" "RESUME${TAB}HIMMEL-53${TAB}"
lacks "(8436) the arming chief is not offered the To Do ticket it armed" "$a8f" "${TAB}HIMMEL-56${TAB}"
lacks "(8436) the other chief on the chain is not offered a To Do ticket a chief-A worker holds" "$b8f" "${TAB}HIMMEL-56${TAB}"
has "(8436) the other chief is still offered a ticket no worker holds" "$b8f" "${TAB}HIMMEL-57${TAB}"
printf '# live\n> **Writes:** scripts/lib/r7.sh\n- 10:30 WRAPPED - done\n' > "$W56"
b8w="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20)"
has "(8436) a WRAPPED worker of the other chief no longer holds its ticket" "$b8w" "${TAB}HIMMEL-56${TAB}"
lacks "(8436) a still-live worker of the other chief keeps holding its ticket" "$b8w" "${TAB}HIMMEL-53${TAB}"
mkfleet "$C8/HIMMEL-nextleg-2026-10-31MA-other-chief.fleet.json" "N11:$C8/HIMMEL-57-N11-elsewhere-2026-10-31.md"
printf '# live\n' > "$C8/HIMMEL-57-N11-elsewhere-2026-10-31.md"
b8o="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20)"
has "(8436) a worker of a different chain does not hold its ticket here" "$b8o" "${TAB}HIMMEL-57${TAB}"
ago "$W53" 48
b8s="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20 --resume-only)"
lacks "(8436) inactivity alone cannot clear unknown sibling ownership" "$b8s" "RESUME${TAB}HIMMEL-53${TAB}"
touch "$W53"
printf '{"schema":1,"workers":["N1",{"doc":null,"label":"N2"},{"doc":5,"label":"N3"},{"label":"N4"}]}\n' > "$C8/HIMMEL-nextleg-2026-10-31MD-roadmap-chief.fleet.json"
b8m="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20)"
has "(8436) malformed sibling manifests do not stop the list" "$b8m" "${TAB}HIMMEL-57${TAB}"
lacks "(8436) a good sibling still holds its ticket beside malformed ones" "$b8m" "RESUME${TAB}HIMMEL-53${TAB}"
b8a="$(NEXT_DISPATCH_SIBLING_MAX_AGE_MIN=abc run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20)"
has "(8436) a non-integer sibling age window does not stop the list" "$b8a" "${TAB}HIMMEL-57${TAB}"
lacks "(8436) a non-integer sibling age window reads as the default" "$b8a" "RESUME${TAB}HIMMEL-53${TAB}"
M_SAVE="$M"; M="$M8"
mk HIMMEL-58 "In Progress" High '[]' '["v1.0.1"]' '[]' "bundle sibling of a chief A worker" "Edit scripts/lib/r9.sh only."
M="$M_SAVE"
W59="$C8/HIMMEL-59-N12-bundle-2026-10-31.md"
printf '# bundle — HIMMEL-59 / 58\n> **Writes:** scripts/lib/r10.sh\n' > "$W59"
mkfleet "$C8/HIMMEL-nextleg-2026-10-31MF-roadmap-chief.fleet.json" "N12:$W59"
b8t="$(run8 "$C8/HIMMEL-nextleg-2026-10-31MB-roadmap-chief.fleet.json" --top 20 --resume-only)"
lacks "a worker of the other chief owns the sibling its doc title names" "$b8t" "RESUME${TAB}HIMMEL-58${TAB}"

export GHL_DIR="$WORK/ghl"; mkdir -p "$GHL_DIR"
cat > "$WORK/gh-l" <<'EOF'
#!/usr/bin/env bash
# no open PRs; `pr list --head <branch> --state all` answers from $GHL_DIR/<branch with / as _>: one PR state per line
prev=""; lim=30; br=""; state=""   # gh pr list shows 30 results unless --limit says more
for a in "$@"; do
    [ "$prev" = --limit ] && lim="$a"
    [ "$prev" = --head ] && br="$a"
    [ "$prev" = --state ] && state="$a"
    prev="$a"
done
if [ -n "$br" ]; then
    [ "$1 ${2:-}" = "pr list" ] && [ "$state" = all ] || exit 2
    f="$GHL_DIR/${br//\//_}"
    if [ -f "$f" ]; then head -n "$lim" "$f" || exit 1; fi
fi
exit 0
EOF
chmod +x "$WORK/gh-l"
runl() {
    local flag="$1" mir="$2" man="$3"; shift 3
    HIMMEL_FLAG_STACKED_SERIES="$flag" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh-l" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" bash "$SUT" --classify --workers-from "$man" "$@" 2>/dev/null
}
led() { python3 -I "$HERE/series-ledger.py" "$@" > /dev/null; }
backdate() {
    python3 -I -c 'import datetime, json, sys
p = sys.argv[1]
d = json.load(open(p))
t = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=float(sys.argv[2]))).strftime("%Y-%m-%dT%H:%M:%SZ")
for x in d["passes"]:
    x["at"] = t
json.dump(d, open(p, "w"))' "$1" "$2"
}
newbucket() { B="$WORK/b-$1"; mkdir -p "$B/series"; }

newmir lg
mk HIMMEL-871 "To Do" High '[]' '["v1.0.1"]' '[]' "wants app.js, held by the ledger" "$APP"
mk HIMMEL-872 "To Do" High '[]' '["v1.0.1"]' '[]' "free ticket" "Edit scripts/lib/free-l.sh."
mk HIMMEL-873 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file whose PR merged" "Edit scripts/lib/rel-l.sh."
mk HIMMEL-874 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file whose PR is open" "Edit scripts/lib/open-l.sh."
mk HIMMEL-875 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file gh knows no PR for" "Edit scripts/lib/nopr-l.sh."
mk HIMMEL-876 "To Do" High '[]' '["v1.0.1"]' '[]' "wants an abandoned item's file" "Edit scripts/lib/aband-l.sh."
mk HIMMEL-877 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file whose PR closed" "Edit scripts/lib/closed-l.sh."
mk HIMMEL-878 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file whose branch has 31 PRs, the 31st open" "Edit scripts/lib/many-l.sh."
LM="$M"
newbucket lg
PRED="$B/HIMMEL-9000-N1-pred.md"; SUCC="$B/HIMMEL-9000-N2-succ-RESUME.md"
printf '# pred\n> **Writes:** scripts/config-ui/app.js\n- 09:00 LIVE - started\n- 09:50 WRAPPED - handed off\n' > "$PRED"
printf '# resume\n' > "$SUCC"
mkfleet "$B/fleet.json" "N1:$PRED"
SER="$B/series/s1.json"
led create --ledger "$SER" --sid s1 --completes-ticket no --writer "$PRED"
led add-item --ledger "$SER" --key HIMMEL-9001 --writes scripts/config-ui/app.js --state committed
led add-item --ledger "$SER" --key HIMMEL-9002 --writes scripts/lib/rel-l.sh --state published --publish-branch series/s1/HIMMEL-9002
led add-item --ledger "$SER" --key HIMMEL-9003 --writes scripts/lib/open-l.sh --state published --publish-branch series/s1/HIMMEL-9003
led add-item --ledger "$SER" --key HIMMEL-9004 --writes scripts/lib/nopr-l.sh --state published --publish-branch series/s1/HIMMEL-9004
led add-item --ledger "$SER" --key HIMMEL-9005 --writes scripts/lib/aband-l.sh --state abandoned
led add-item --ledger "$SER" --key HIMMEL-9006 --writes scripts/lib/closed-l.sh --state published --publish-branch series/s1/HIMMEL-9006
led add-item --ledger "$SER" --key HIMMEL-9007 --writes scripts/lib/many-l.sh --state published --publish-branch series/s1/HIMMEL-9007
led pass --ledger "$SER" --from "$PRED" --to "$SUCC"
{ n=0; while [ "$n" -lt 30 ]; do echo MERGED; n=$((n + 1)); done; echo OPEN; } > "$GHL_DIR/series_s1_HIMMEL-9007"
printf 'MERGED\n' > "$GHL_DIR/series_s1_HIMMEL-9002"
printf 'OPEN\n' > "$GHL_DIR/series_s1_HIMMEL-9003"
printf 'CLOSED\n' > "$GHL_DIR/series_s1_HIMMEL-9006"
lg1="$(runl 1 "$LM" "$B/fleet.json" --why)"
has "(8349 S1b) F3: a committed item still overlaps its file after the predecessor WRAPPED" "$lg1" "# overlap HIMMEL-871 scripts/config-ui/app.js with series s1"
has "(8349 S1b) F3: the overlapping candidate still has its dispatch row" "$lg1" "LOCAL${TAB}HIMMEL-871${TAB}"
has "(8349 S1b) a ticket the ledger does not hold still lists" "$lg1" "LOCAL${TAB}HIMMEL-872${TAB}"
has "(8349 S1b) F4 hold-end: a published item whose PR gh reports merged holds nothing" "$lg1" "LOCAL${TAB}HIMMEL-873${TAB}"
has "(8349 S1b) a published item whose PR is open keeps overlapping" "$lg1" "# overlap HIMMEL-874 scripts/lib/open-l.sh with series s1"
has "(8349 S1b) a published item gh knows no PR for keeps overlapping" "$lg1" "# overlap HIMMEL-875 scripts/lib/nopr-l.sh with series s1"
has "(8349 S1b) an abandoned item holds nothing" "$lg1" "LOCAL${TAB}HIMMEL-876${TAB}"
has "(8349 S1b) a published item whose PR gh reports closed holds nothing" "$lg1" "LOCAL${TAB}HIMMEL-877${TAB}"
has "(8349 S1b) a PR beyond gh's default 30 results still overlaps the file" "$lg1" "# overlap HIMMEL-878 scripts/lib/many-l.sh with series s1"
lacks "(8349 S1b) a fresh pass is no orphan" "$lg1" "SERIES-ORPHAN"
flag_off_rows() {
    local listing
    listing=$(runl 0 "$LM" "$B/fleet.json" --why) || return 1
    sed '/^# source mirror_age_min=/d' <<< "$listing"
}
off1=$(flag_off_rows) || exit 1
mv "$B/series" "$B/series.off" || exit 1
off2=$(flag_off_rows) || exit 1
mv "$B/series.off" "$B/series" || exit 1
[ "$off1" = "$off2" ] && pass "(8349 S1b) flag off: a ledger present gives output byte-identical to no ledger" || fail "(8349 S1b) flag off output differs with a ledger present"
has "(8349 S1b) flag off lists the ledger-held ticket as before" "$off1" "LOCAL${TAB}HIMMEL-871${TAB}"

mkorph() {
    newbucket "$1"; WDOC="$B/HIMMEL-9100-N3-$1-RESUME.md"
    printf '# resume\n> **Writes:** none named\n%s' "$2" > "$WDOC"
    if [ "$3" = 1 ]; then mkfleet "$B/fleet.json" "N3:$WDOC"; else mkfleet "$B/fleet.json"; fi
    SER="$B/series/o-$1.json"
    if [ "$4" = pass ]; then
        led create --ledger "$SER" --sid "o-$1" --completes-ticket no --writer "$B/prev.md"
        led pass --ledger "$SER" --from "$B/prev.md" --to "$WDOC"
        backdate "$SER" "$5"
    else
        led create --ledger "$SER" --sid "o-$1" --completes-ticket no --writer "$WDOC"
        ago "$SER" "$5"
    fi
}
mkorph o1 "" 0 pass 3
o1="$(runl 1 "$LM" "$B/fleet.json")"
has "(8349 S1b) F4: a RESUME writer with no marker and no manifest entry 3 h after the pass is an orphan" "$o1" "SERIES-ORPHAN o-o1 $WDOC"
o1off="$(runl 0 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) flag off prints no SERIES-ORPHAN" "$o1off" "SERIES-ORPHAN"
mkorph o2 "- 10:00 LIVE - started
" 0 pass 3
o2="$(runl 1 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) F4: a writer doc with a LIVE marker is no orphan" "$o2" "SERIES-ORPHAN"
mkorph o3 "" 1 pass 3
o3="$(runl 1 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) F4: a writer doc the manifest lists is no orphan" "$o3" "SERIES-ORPHAN"
mkorph o4 "" 0 pass 1
o4="$(runl 1 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) a pass 1 h ago is inside the 2 h window" "$o4" "SERIES-ORPHAN"
mkorph o5 "" 0 create 3
o5="$(runl 1 "$LM" "$B/fleet.json")"
has "(8349 S1b) a series with no pass counts from the ledger's last write" "$o5" "SERIES-ORPHAN o-o5 $WDOC"
mkorph o6 "" 0 create 0
o6="$(runl 1 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) a freshly created ledger is no orphan" "$o6" "SERIES-ORPHAN"
newbucket bad; printf 'not json\n' > "$B/series/bad.json"; mkfleet "$B/fleet.json"
bad="$(runl 1 "$LM" "$B/fleet.json")"
has "(8349 S1b) an unreadable ledger marks the live workers unknown" "$bad" "live workers unknown"
newbucket nodir; rmdir "$B/series"; mkfleet "$B/fleet.json"
nodir="$(runl 1 "$LM" "$B/fleet.json")"
lacks "(8349 S1b) a bucket with no series directory is not unknown" "$nodir" "live workers unknown"
newbucket perm; mkfleet "$B/fleet.json"; chmod 000 "$B/series"
if [ "$(id -u)" -eq 0 ]; then
    pass "(8349 S1b) an unlistable series directory marks the live workers unknown (skipped: root lists it anyway)"
else
    perm="$(runl 1 "$LM" "$B/fleet.json")"
    has "(8349 S1b) an unlistable series directory marks the live workers unknown" "$perm" "live workers unknown"
fi
chmod 755 "$B/series"

newmir s85
mk HIMMEL-851 "To Do" High '[]' '["v1.0.1"]' '[]' "wants app.js" "$APP"
mk HIMMEL-854 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file only the ledger holds" "Edit scripts/lib/led-only-85.sh."
mk HIMMEL-853 "To Do" High '[]' '["v1.0.1"]' '[]' "free ticket" "Edit scripts/lib/free-85.sh."
S85="$M"
newbucket s85
SW="$B/HIMMEL-9200-N1-series.md"
SL="$B/series/s85.json"
printf '# live\n> **Series:** s85 %s — read docs/handover/worker-sections/series.md\n> **Writes:** scripts/config-ui/app.js\n- 09:00 LIVE - started\n' "$SL" > "$SW"
mkfleet "$B/fleet.json" "N1:$SW"
led create --ledger "$SL" --sid s85 --completes-ticket no --writer "$SW"
led add-item --ledger "$SL" --key HIMMEL-9201 --writes scripts/config-ui/app.js --state committed
led add-item --ledger "$SL" --key HIMMEL-9202 --writes scripts/lib/led-only-85.sh --state authoring
s85a="$(runl 1 "$S85" "$B/fleet.json" --why)"
has "(8529) a series worker's Series line plus its ledger gives STACKABLE <KEY> <writer doc>" "$s85a" "STACKABLE HIMMEL-851 $SW"
lacks "(8529) the stackable candidate has no dispatch row" "$s85a" "LOCAL${TAB}HIMMEL-851${TAB}"
lacks "(8529) the stackable candidate is not an ordinary collision" "$s85a" "# drop HIMMEL-851 collision"
has "(8529) a file only the series ledger holds is stackable on its writer" "$s85a" "STACKABLE HIMMEL-854 $SW"
has "(8529) a free ticket still lists beside the series worker" "$s85a" "LOCAL${TAB}HIMMEL-853${TAB}"
cat > "$WORK/jira85" <<'EOF'
#!/usr/bin/env bash
case "$2" in *-854) st=Done ;; *) st='To Do' ;; esac
printf '%s\tTask\t%s\tlive\n' "$2" "$st"
EOF
chmod +x "$WORK/jira85"
s85live="$(HIMMEL_FLAG_STACKED_SERIES=1 NEXT_DISPATCH_MIRROR="$S85" NEXT_DISPATCH_GH_CMD="$WORK/gh-l" NEXT_DISPATCH_JIRA_CMD="$WORK/jira85" bash "$SUT" --workers-from "$B/fleet.json" --why)"
s85rows="$(grep '^STACKABLE ' <<< "$s85live")"
has "11797: a plain run prints STACKABLE for a ticket that is live To Do" "$s85rows" "-851 $SW"
lacks "11797: and none for one that is live Done" "$s85rows" "-854 "
has "11797: which is dropped with its live status" "$s85live" "-854 live status Done"
s85off="$(runl 0 "$S85" "$B/fleet.json" --why)"
lacks "(8529) flag off prints no STACKABLE for a new-format series worker" "$s85off" "STACKABLE"
led add-item --ledger "$SL" --key HIMMEL-9203 --writes scripts/lib/c85.sh --state planned
led add-item --ledger "$SL" --key HIMMEL-9204 --writes scripts/lib/d85.sh --state planned
s85c="$(runl 1 "$S85" "$B/fleet.json" --why)"
lacks "(8529) a ledger of 4 live items takes no STACKABLE" "$s85c" "STACKABLE"
has "(8529) a full series still prints the file overlap" "$s85c" "# overlap HIMMEL-851 "
led set --ledger "$SL" --key HIMMEL-9204 state=abandoned
s85d="$(runl 1 "$S85" "$B/fleet.json" --why)"
has "(8529) an abandoned item frees a seat" "$s85d" "STACKABLE HIMMEL-851 $SW"
M="$S85"; mk HIMMEL-855 "To Do" High '[]' '["v1.0.1"]' '[]' "wants a file only the stale ledger holds" "Edit scripts/lib/stale-85.sh."
led create --ledger "$B/series/stale.json" --sid stale --completes-ticket no --writer "$SW" || exit 1
led add-item --ledger "$B/series/stale.json" --key HIMMEL-9206 --writes scripts/lib/stale-85.sh --state committed || exit 1
mkdoc "$B/HIMMEL-9230-N4-plain.md" 0 "" || exit 1
mkfleet "$B/fleet-two.json" "N1:$SW" "N4:$B/HIMMEL-9230-N4-plain.md" || exit 1
s85g="$(runl 1 "$S85" "$B/fleet.json" --why)" || exit 1
s85f="$(runl 1 "$S85" "$B/fleet-two.json" --why)" || exit 1
has "(8529) the named ledger still gives STACKABLE with a stale ledger beside it" "$s85g" "STACKABLE HIMMEL-851 $SW"
lacks "(8529) a file only a stale ledger with the same writer holds is not STACKABLE on the worker" "$s85g" "STACKABLE HIMMEL-855"
led add-item --ledger "$SL" --key HIMMEL-9205 --writes scripts/lib/e85.sh --state planned
s85h="$(runl 1 "$S85" "$B/fleet.json" --why)"
lacks "(8529) a full named ledger stays full with a stale ledger beside it" "$s85h" "STACKABLE HIMMEL-851"
newbucket cnt85
mkdoc "$B/HIMMEL-9250-N6-count.md" 4 ""
mkfleet "$B/fleet.json" "N6:$B/HIMMEL-9250-N6-count.md"
led create --ledger "$B/series/cnt.json" --sid cnt --completes-ticket no --writer "$B/HIMMEL-9250-N6-count.md" || fail "(8529) setup: the count ledger was not created"
led add-item --ledger "$B/series/cnt.json" --key HIMMEL-9251 --writes scripts/config-ui/app.js --state committed || fail "(8529) setup: the count ledger item was not added"
s85i="$(runl 1 "$S85" "$B/fleet.json" --why)"
lacks "(8529) a numbered block of 4 items takes no STACKABLE when its ledger lists one" "$s85i" "STACKABLE HIMMEL-851"
printf '# live\n> **Series:** gone %s/gone.json — read docs/handover/worker-sections/series.md\n> **Writes:** scripts/config-ui/app.js\n' "$B/series" > "$B/HIMMEL-9220-N3-noledger.md"
mkfleet "$B/fleet-nl.json" "N3:$B/HIMMEL-9220-N3-noledger.md"
s85e="$(runl 1 "$S85" "$B/fleet-nl.json" --why)"
lacks "(8529) a Series line with no ledger offers no STACKABLE room" "$s85e" "STACKABLE"
lacks "(8529) a series worker plus a second worker on the file is not STACKABLE" "$s85f" "STACKABLE HIMMEL-851"

newbucket old85
mkdoc "$B/HIMMEL-9210-N2-old.md" 2 ""
mkfleet "$B/fleet-old.json" "N2:$B/HIMMEL-9210-N2-old.md"
SL2="$B/series/old.json"
led create --ledger "$SL2" --sid old --completes-ticket no --writer "$B/HIMMEL-9210-N2-old.md"
led add-item --ledger "$SL2" --key HIMMEL-9211 --writes scripts/config-ui/app.js --state committed
s85b="$(runl 1 "$S85" "$B/fleet-old.json" --why)"
has "(8529) a numbered-block series worker whose ledger names it as writer is one holder" "$s85b" "STACKABLE HIMMEL-851 $B/HIMMEL-9210-N2-old.md"

newmir fam
mk HIMMEL-870 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task in docs/handover" "Edit docs/handover/fa-85.md."
mk HIMMEL-871 "To Do" High '[]' '["v1.0.1"]' '[]' "another sub-task in docs/handover" "Edit docs/handover/sub/fb-85.md."
mk HIMMEL-872 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task of another parent in docs/handover" "Edit docs/handover/fc-85.md."
mk HIMMEL-873 "To Do" High '[]' '["v1.0.1"]' '[]' "a lone sub-task of a third parent" "Edit scripts/lib/fd-85.sh."
mk HIMMEL-874 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task of the first parent in another family" "Edit scripts/lib/fe-85.sh."
mk HIMMEL-875 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task of the first parent spanning two families" "Edit docs/handover/ff-85.md and scripts/lib/ff-85.sh."
mk_platform_family_ticket || exit 1
mk HIMMEL-877 "To Do" High '[]' '["v1.0.1"]' '[]' "parked: a sub-task in docs/handover" "Edit docs/handover/fh-85.md."
mk HIMMEL-878 "To Do" High '["residual-depth-1"]' '["v1.0.1"]' '[]' "a residual sub-task in docs/handover" "Edit docs/handover/fi-85.md."
mk HIMMEL-879 "To Do" High '[]' '["v1.0.1"]' '["HIMMEL-9390"]' "a sub-task blocked by a ticket reopened live" "Edit docs/handover/fj-85.md."
mk HIMMEL-9390 "Done" High '[]' '["v1.0.1"]' '[]' "a blocker the mirror calls Done" "Edit scripts/lib/fk-85.sh."
mk HIMMEL-881 "To Do" High '[]' '["v1.0.1"]' '[]' "the unblocked sibling of the blocked sub-task" "Edit docs/handover/fl-85.md."
for k in 870 871 872 873 874 875 876 877 878 879 881; do retype "$M/HIMMEL-$k.md" "Sub-task"; done
reparent "$M/HIMMEL-877.md" HIMMEL-860; reparent "$M/HIMMEL-878.md" HIMMEL-860; reparent "$M/HIMMEL-879.md" HIMMEL-863; reparent "$M/HIMMEL-881.md" HIMMEL-863
reparent "$M/HIMMEL-876.md" HIMMEL-860; reparent "$M/HIMMEL-870.md" HIMMEL-860; reparent "$M/HIMMEL-871.md" HIMMEL-860; reparent "$M/HIMMEL-875.md" HIMMEL-860
reparent "$M/HIMMEL-872.md" HIMMEL-861; reparent "$M/HIMMEL-873.md" HIMMEL-862; reparent "$M/HIMMEL-874.md" HIMMEL-860
FAM="$M"
newbucket fam; mkfleet "$B/fleet.json"
fam1="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="In Progress" runl 1 "$FAM" "$B/fleet.json")"
lacks "(8529) a parked: sub-task is in no family row" "$fam1" "HIMMEL-877"
lacks "(8529) a residual-depth sub-task with no admission is in no family row" "$fam1" "HIMMEL-878"
lacks "(8529) a sub-task whose Done blocker reopened live is in no family row" "$fam1" "HIMMEL-879"
famd="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="Done" runl 1 "$FAM" "$B/fleet.json")"
has "(8529) a sub-task whose blocker is Done live is in its family row" "$famd" "SERIES FAMILY docs/handover HIMMEL-879,HIMMEL-881"
mk HIMMEL-882 "To Do" High '[]' '["v1.0.2"]' '["HIMMEL-9391"]' "a later-version sub-task blocked by another ticket" "Edit docs/handover/fm-85.md."
retype "$M/HIMMEL-882.md" "Sub-task"; reparent "$M/HIMMEL-882.md" HIMMEL-863
# shellcheck disable=SC2016  # the $ names are literal text of the fake Jira CLI, expanded when it runs
printf '#!/usr/bin/env bash\n[ "$1" = get ] || exit 2\nprintf "%%s\\n" "$2" >> "$LIVE_LOG"\nprintf "%%s\\tTask\\t%%s\\tt\\n" "$2" "$LIVE_STATUS"\n' > "$WORK/jira-logged"; chmod +x "$WORK/jira-logged"
: > "$WORK/live-reads.log"
NEXT_DISPATCH_JIRA_CMD="$WORK/jira-logged" LIVE_LOG="$WORK/live-reads.log" LIVE_STATUS="Done" runl 1 "$FAM" "$B/fleet.json" > /dev/null
has "(8529) a family member's blocker is read live" "$(cat "$WORK/live-reads.log")" "HIMMEL-9390"
lacks "(8529) a sub-task outside the earliest version has its blocker left unread" "$(cat "$WORK/live-reads.log")" "HIMMEL-9391"
has "(8529) sub-tasks of one parent in one directory family give a SERIES FAMILY row" "$fam1" "SERIES FAMILY docs/handover HIMMEL-870,HIMMEL-871"
lacks "(8529) a sub-task of another parent is not in the family row" "$fam1" "HIMMEL-872"
lacks "(8529) a lone sub-task of its parent gives no family row" "$fam1" "SERIES FAMILY scripts/lib"
lacks "(8529) a sub-task spanning two families is in no family row" "$fam1" "HIMMEL-875"
lacks "(8529) a sub-task the host platform filter drops is in no family row" "$fam1" "HIMMEL-876"
fam0="$(runl 0 "$FAM" "$B/fleet.json")"
lacks "(8529) flag off prints no SERIES FAMILY row" "$fam0" "SERIES FAMILY"
printf '# live\n> **Writes:** docs/handover/fa-85.md\n' > "$B/HIMMEL-9240-N5-holder.md"
mkfleet "$B/fleet-h.json" "N5:$B/HIMMEL-9240-N5-holder.md"
fam2="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="In Progress" runl 1 "$FAM" "$B/fleet-h.json")"
has "(8529) a sub-task a live worker names still gives its family row (a held file no longer filters it)" "$fam2" "SERIES FAMILY docs/handover HIMMEL-870,HIMMEL-871"

PM_STATE="$WORK/pm"; mkdir -p "$PM_STATE/workers"
export PR_BODY_DIR="$WORK/prbody"; mkdir -p "$PR_BODY_DIR"
printf 'Slice one.\n\nRemaining: slice two and the {brace} reader\n' > "$PR_BODY_DIR/5001"
printf 'Slice one, no tail.\n' > "$PR_BODY_DIR/5002"
printf 'Remaining: the other half\n' > "$PR_BODY_DIR/5003"
printf 'Remaining:\n\nAn unrelated section follows.\n' > "$PR_BODY_DIR/5004"
MPM="$WORK/mpm/HIMMEL"; mkdir -p "$MPM"
M_SAVE="$M"; M="$MPM"
mk HIMMEL-80 "In Progress" Medium '[]' '[]' '[]' "partial with a remaining line" "Edit scripts/lib/pm1.sh."
mk HIMMEL-81 "In Progress" Medium '[]' '[]' '[]' "partial without a remaining line" "Edit scripts/lib/pm2.sh."
mk HIMMEL-82 "To Do" Medium '[]' '[]' '[]' "demoted to To Do after a partial merge" "Edit scripts/lib/pm3.sh."
mk HIMMEL-83 "To Do" Medium '[]' '[]' '[]' "plain to do" "Edit scripts/lib/pm4.sh."
mk HIMMEL-84 "In Progress" Medium '[]' '[]' '[]' "partial with an empty remaining line" "Edit scripts/lib/pm5.sh."
mk HIMMEL-85 "In Progress" Medium '[]' '[]' '[]' "partial whose PR body gh cannot read" "Edit scripts/lib/pm6.sh."
M="$M_SAVE"
cat > "$PM_STATE/status-events.jsonl" <<'EOF'
{"ts":"t","event":"merge","key":"HIMMEL-80","pr":"5001","contract":"no","result":"noop"}
{"ts":"t","event":"derive","key":"HIMMEL-80","pr":"5001","result":"moved","rule":"D3"}
{"ts":"t","event":"merge","key":"HIMMEL-81","pr":"5002","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-82","pr":"5003","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-84","pr":"5004","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-85","pr":"5005","contract":"no","result":"noop"}
EOF
NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pm bash "$SUT" --classify --workers-dir "$PM_STATE/workers" --workers-from "$WORK/fleet5.json" || exit 1
pm=$RESULT_OUT
has "a partial merge with a Remaining: line is a RESUME row" "$pm" "RESUME	HIMMEL-80"
has "its RESUME row names the merged PR and the Remaining: text" "$(printf '%s\n' "$pm" | grep "$KP-80	")" "partial=PR #5001 merged, Remaining: slice two and the {brace} reader"
has "a partial merge without a Remaining: line is flagged as needing a chief note" "$pm" "NEEDS-CHIEF-NOTE HIMMEL-81: merged PR #5002 has no Remaining: line and no deferred line under ## Ticket coverage, needs a chief note"
lacks "a partial merge without a Remaining: line is not dispatchable" "$pm" "	HIMMEL-81	"
has "a To Do ticket with a merged partial PR is a RESUME row" "$pm" "RESUME	HIMMEL-82"
has "and its RESUME row carries the PR's Remaining: text" "$(printf '%s\n' "$pm" | grep "$KP-82	")" "Remaining: the other half"
lacks "a To Do ticket with a merged partial PR is never an ordinary row" "$pm" "LOCAL	HIMMEL-82"
has "a plain To Do ticket is still an ordinary row" "$pm" "LOCAL	HIMMEL-83"
mkdir -p "$WORK/pm-bad/workers" "$WORK/pm-bad/status-events.jsonl"
NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmb bash "$SUT" --classify --workers-dir "$WORK/pm-bad/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmb=$RESULT_OUT
has "an unreadable status log is warned about, not silently read as empty" "$pmb" "# warn: $WORK/pm-bad/status-events.jsonl is unreadable"
has "an empty Remaining: line does not borrow the next line's text" "$pm" "NEEDS-CHIEF-NOTE HIMMEL-84"
lacks "an empty Remaining: line is not a RESUME row" "$pm" "RESUME	HIMMEL-84"
has "a PR body gh cannot read is reported as unreadable, not as missing a Remaining: line" "$pm" "NEEDS-CHIEF-NOTE HIMMEL-85: merged PR #5005 body could not be read (gh failed)"

PMC_STATE="$WORK/pmc"; mkdir -p "$PMC_STATE/workers"
MPMC="$WORK/mpmc/HIMMEL"; mkdir -p "$MPMC"
printf '## Summary\nslice one\n\n## Ticket coverage\n- slice one: done\n- rest: deferred → HIMMEL-9\n' > "$PR_BODY_DIR/5101"
printf '## Ticket coverage\n- slice one: done\n- rest: deferred -> HIMMEL-121\n' > "$PR_BODY_DIR/5102"
printf 'Remaining: the reader\n\n## Ticket coverage\n- the writer: deferred → HIMMEL-9\n' > "$PR_BODY_DIR/5103"
printf '## Ticket coverage\n- slice one: done\n- slice two: done\n' > "$PR_BODY_DIR/5104"
printf '## Ticket coverage\n- rest: deferred → HIMMEL-9\n- more: deferred → HIMMEL-10\n\n## Notes\n- not a coverage line: deferred → HIMMEL-77\n' > "$PR_BODY_DIR/5105"
printf '## Ticket coverage\n- rest: deferred → HIMMEL-9\n' > "$PR_BODY_DIR/5106"
printf 'Remaining: the half no one took\n' > "$PR_BODY_DIR/5107"
printf '## Ticket coverage\n- slice one: done\n\n### Handed on\n- rest: deferred → HIMMEL-9\n' > "$PR_BODY_DIR/5108"
printf 'Remaining: the reader\tand the writer\n' > "$PR_BODY_DIR/5109"
printf '## Ticket coverage\n- rest: deferred → HIMMEL-9\n##\n- after: deferred → HIMMEL-77\n' > "$PR_BODY_DIR/5110"
M_SAVE="$M"; M="$MPMC"
mk HIMMEL-128 "In Progress" Medium '[]' '[]' '[]' "an empty heading ends the coverage section" "Edit scripts/lib/pc9.sh."
mk HIMMEL-126 "In Progress" Medium '[]' '[]' '[]' "a deferred line under a level-three heading inside the coverage" "Edit scripts/lib/pc7.sh."
mk HIMMEL-127 "In Progress" Medium '[]' '[]' '[]' "a Remaining line holding a tab" "Edit scripts/lib/pc8.sh."
mk HIMMEL-120 "In Progress" Medium '[]' '[]' '[]' "coverage hands the whole remainder to HIMMEL-9" "Edit scripts/lib/pc1.sh."
mk HIMMEL-121 "In Progress" Medium '[]' '[]' '[]' "coverage defers to the ticket itself" "Edit scripts/lib/pc2.sh."
mk HIMMEL-122 "In Progress" Medium '[]' '[]' '[]' "a Remaining line beside a deferred line" "Edit scripts/lib/pc3.sh."
mk HIMMEL-123 "In Progress" Medium '[]' '[]' '[]' "coverage of done lines only" "Edit scripts/lib/pc4.sh."
mk HIMMEL-124 "In Progress" Medium '[]' '[]' '[]' "deferred to two tickets, a later section also defers" "Edit scripts/lib/pc5.sh."
mk HIMMEL-125 "In Progress" Medium '[]' '[]' '[]' "one slice handed off, one slice remaining" "Edit scripts/lib/pc6.sh."
M="$M_SAVE"
cat > "$PMC_STATE/status-events.jsonl" <<'EOF'
{"ts":"t","event":"merge","key":"HIMMEL-120","pr":"5101","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-121","pr":"5102","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-122","pr":"5103","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-123","pr":"5104","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-124","pr":"5105","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-125","pr":"5106","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-125","pr":"5107","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-126","pr":"5108","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-127","pr":"5109","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-128","pr":"5110","contract":"no","result":"noop"}
EOF
NEXT_DISPATCH_MIRROR="$MPMC" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmc bash "$SUT" --classify --workers-dir "$PMC_STATE/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmc=$RESULT_OUT
has "a coverage-only partial PR handing its remainder to another ticket is HANDED-OFF" "$pmc" "HANDED-OFF HIMMEL-120: remainder on HIMMEL-9"
lacks "a coverage-only partial PR is not NEEDS-CHIEF-NOTE" "$pmc" "NEEDS-CHIEF-NOTE HIMMEL-120"
lacks "a handed-off ticket is not a RESUME row" "$pmc" "RESUME	HIMMEL-120"
has "a deferred line naming the ticket itself stays a RESUME row" "$pmc" "RESUME	HIMMEL-121"
has "and its RESUME row carries the deferred line as Remaining:" "$(printf '%s\n' "$pmc" | grep "$KP-121	")" "partial=PR #5102 merged, Remaining: rest: deferred -> HIMMEL-121"
lacks "a self-deferred ticket is not HANDED-OFF" "$pmc" "HANDED-OFF HIMMEL-121"
has "a Remaining: line beside a deferred line is a RESUME row" "$pmc" "RESUME	HIMMEL-122"
has "and its RESUME row carries both" "$(printf '%s\n' "$pmc" | grep "$KP-122	")" "Remaining: the reader; the writer: deferred → HIMMEL-9"
lacks "a Remaining: line keeps the ticket out of HANDED-OFF" "$pmc" "HANDED-OFF HIMMEL-122"
has "a coverage of done lines only is NEEDS-CHIEF-NOTE" "$pmc" "NEEDS-CHIEF-NOTE HIMMEL-123: merged PR #5104 has no Remaining: line and no deferred line under ## Ticket coverage"
has "the NEEDS-CHIEF-NOTE row names the one action that clears it" "$pmc" "add one to PR #5104's body"
has "a remainder deferred to several tickets names them all" "$pmc" "HANDED-OFF HIMMEL-124: remainder on HIMMEL-9, HIMMEL-10"
lacks "a deferred line outside ## Ticket coverage is not read" "$pmc" "HIMMEL-77"
has "a ticket with one handed-off and one remaining partial PR is a RESUME row" "$pmc" "RESUME	HIMMEL-125"
has "and its RESUME row carries both PRs" "$(printf '%s\n' "$pmc" | grep "$KP-125	")" "partial=PR #5107 merged, Remaining: the half no one took"
lacks "a ticket with a remaining partial PR is not HANDED-OFF" "$pmc" "HANDED-OFF HIMMEL-125"
has "a deferred line under a ### heading inside the coverage section is still read" "$pmc" "HANDED-OFF HIMMEL-126: remainder on HIMMEL-9"
has "an empty heading ends the coverage section, so a later deferred line is not read" "$pmc" "HANDED-OFF HIMMEL-128: remainder on HIMMEL-9"
has "a tab inside a Remaining: line does not break the reader's answer line" "$(printf '%s\n' "$pmc" | grep "$KP-127	")" "partial=PR #5109 merged, Remaining: the reader and the writer"

PMD_STATE="$WORK/pmd"; mkdir -p "$PMD_STATE/workers"
MPMD="$WORK/mpmd/HIMMEL"; mkdir -p "$MPMD"
printf '## Ticket coverage\n- rest: deferred -> HIMMEL-9\n' > "$PR_BODY_DIR/5111"
printf '## Ticket coverage\n- more: deferred -> HIMMEL-9\n' > "$PR_BODY_DIR/5112"
printf '## Ticket coverage\n- rest: deferred -> HIMMEL-131\n' > "$PR_BODY_DIR/5113"
printf '## Ticket coverage\n- rest: deferred -> after HIMMEL-9 merges, stays here\n' > "$PR_BODY_DIR/5114"
printf '## Ticket coverage\n- rest: deferred -> HIMMEL-9, HIMMEL-10\n' > "$PR_BODY_DIR/5115"
M_SAVE="$M"; M="$MPMD"
mk HIMMEL-132 "In Progress" Medium '[]' '[]' '[]' "a deferred line whose key is not last stays remaining" "Edit scripts/lib/pd4.sh."
mk HIMMEL-133 "In Progress" Medium '[]' '[]' '[]' "a deferred line naming two tickets stays remaining" "Edit scripts/lib/pd5.sh."
mk HIMMEL-129 "In Progress" Medium '[]' '[]' '[]' "two partial PRs hand on to one ticket" "Edit scripts/lib/pd1.sh."
mk HIMMEL-130 "In Progress" Medium '[]' '[]' '[]' "the first of two tickets sharing a partial PR" "Edit scripts/lib/pd2.sh."
mk HIMMEL-131 "In Progress" Medium '[]' '[]' '[]' "the second of two tickets sharing a partial PR" "Edit scripts/lib/pd3.sh."
M="$M_SAVE"
cat > "$PMD_STATE/status-events.jsonl" <<'EOF'
{"ts":"t","event":"merge","key":"HIMMEL-129","pr":"5111","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-129","pr":"5112","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-130","pr":"5113","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-131","pr":"5113","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-132","pr":"5114","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-133","pr":"5115","contract":"no","result":"noop"}
EOF
NEXT_DISPATCH_MIRROR="$MPMD" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmd bash "$SUT" --classify --workers-dir "$PMD_STATE/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmd=$RESULT_OUT
has "two partial PRs handing on to one ticket name it once" "$pmd" "HANDED-OFF HIMMEL-129: remainder on HIMMEL-9"
lacks "and not twice" "$pmd" "HIMMEL-9, HIMMEL-9"
has "a PR shared by two tickets hands the first one on to the second" "$pmd" "HANDED-OFF HIMMEL-130: remainder on HIMMEL-131"
has "and the second, whose own key it names, keeps the remainder" "$pmd" "RESUME	HIMMEL-131"
lacks "the second is not handed off on the first's answer" "$pmd" "HANDED-OFF HIMMEL-131"
has "a deferred line whose key is not last stays a RESUME row" "$pmd" "RESUME	HIMMEL-132"
lacks "and does not hand off on the key inside its prose" "$pmd" "HANDED-OFF HIMMEL-132"
has "a deferred line naming two tickets stays a RESUME row (ready-check.sh accepts one key, last)" "$pmd" "RESUME	HIMMEL-133"
lacks "and hands nothing off" "$pmd" "HANDED-OFF HIMMEL-133"

cat > "$WORK/odd-reader.py" <<'EOF'
import json, sys
answers = {140: "garbage", 141: "remaining", 142: "remaining\ta\tb", 143: "handed-off\tHIMMEL-9", 144: "handed-off\tHIMMEL-9\ttext\textra"}
n = int(sys.argv[-1].rsplit("-", 1)[1])
answer = answers[n]
if "--full-units" in sys.argv:
    a = {"kind": "remaining", "handed": [], "text": "x", "nowrite": False, "chief_owed": [], "chief_invalid": [], "owed_lines": []}
    if n == 140: a["kind"] = "garbage"
    if n == 141: del a["text"]
    if n == 142: a["b"] = "b"
    if n == 143: a.update(kind="handed-off", handed=["HIMMEL-9"]); del a["text"]
    if n == 144: a.update(kind="handed-off", handed=["HIMMEL-9"], extra="extra")
    sys.stdout.write(json.dumps({"schema": 1, "answer": a}) + "\n")
else:
    units = "\tnowrite=0\tchief-owed=" if "--units" in sys.argv else ""
    sys.stdout.write(answer + units + "\n")
EOF
PME_STATE="$WORK/pme"; mkdir -p "$PME_STATE/workers"
MPME="$WORK/mpme/HIMMEL"; mkdir -p "$MPME"
M_SAVE="$M"; M="$MPME"
: > "$PME_STATE/status-events.jsonl"
for n in 140 141 142 143 144; do
    printf 'Remaining: x\n' > "$PR_BODY_DIR/52$n"
    mk "HIMMEL-$n" "In Progress" Medium '[]' '[]' '[]' "a partial PR whose reader answers oddly $n" "Edit scripts/lib/pe$n.sh."
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"52%s","contract":"no","result":"noop"}\n' "$n" "$n" >> "$PME_STATE/status-events.jsonl"
done
M="$M_SAVE"
NEXT_DISPATCH_READER="$WORK/odd-reader.py" NEXT_DISPATCH_MIRROR="$MPME" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pme bash "$SUT" --classify --workers-dir "$PME_STATE/workers" --workers-from "$WORK/fleet5.json" || exit 1
pme=$RESULT_OUT
for n in 140 141 142 143 144; do
    has "an odd reader answer ($n) reads as an unreadable body" "$pme" "NEEDS-CHIEF-NOTE HIMMEL-$n: merged PR #52$n body could not be read"
    lacks "and an odd reader answer ($n) is not dispatched" "$pme" "RESUME	HIMMEL-$n"
done

mkdir -p "$WORK/pm2/workers"
printf 'Remaining: the late slice\n' > "$PR_BODY_DIR/5007"
M="$MPM"
mk HIMMEL-86 "To Do" Medium '[]' '[]' '[]' "yes then a newer partial merge" "Edit scripts/lib/pm7.sh."
mk HIMMEL-87 "To Do" Medium '[]' '[]' '[]' "partial then a newer completing merge" "Edit scripts/lib/pm8.sh."
mk HIMMEL-89 "To Do" Medium '[]' '[]' '[]' "partial, completed, then a new partial" "Edit scripts/lib/pm10.sh."
M="$M_SAVE"
printf 'Remaining: the old half\n' > "$PR_BODY_DIR/5010"
printf 'Remaining: the new half\n' > "$PR_BODY_DIR/5012"
cat > "$WORK/pm2/status-events.jsonl" <<'EOF'
{"ts":"t","event":"merge","key":"HIMMEL-86","pr":"5006","contract":"yes","result":"ok"}
{"ts":"t","event":"merge","key":"HIMMEL-86","pr":"5007","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-87","pr":"5008","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-87","pr":"5009","contract":"yes","result":"ok"}
{"ts":"t","event":"merge","key":"HIMMEL-89","pr":"5010","contract":"no","result":"noop"}
{"ts":"t","event":"merge","key":"HIMMEL-89","pr":"5011","contract":"yes","result":"ok"}
{"ts":"t","event":"merge","key":"HIMMEL-89","pr":"5012","contract":"no","result":"noop"}
EOF
NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pm2 bash "$SUT" --classify --workers-dir "$WORK/pm2/workers" --workers-from "$WORK/fleet5.json" || exit 1
pm2=$RESULT_OUT
has "a newer contract=no merge after a contract=yes row is a RESUME row" "$pm2" "RESUME	HIMMEL-86"
has "and its RESUME row names the newer partial PR's Remaining: text" "$(printf '%s\n' "$pm2" | grep "$KP-86	")" "Remaining: the late slice"
lacks "a contract=yes row after a partial merge is done-pending, not a RESUME row" "$pm2" "RESUME	HIMMEL-87"
lacks "and it is not an ordinary row either" "$pm2" "LOCAL	HIMMEL-87"
has "a partial after a completing merge is a RESUME row naming only the new partial" "$(printf '%s\n' "$pm2" | grep "$KP-89	")" "Remaining: the new half"
lacks "and a partial PR a later contract=yes row completed is not named" "$(printf '%s\n' "$pm2" | grep "$KP-89	")" "the old half"

mkdir -p "$WORK/pm3/workers"
cat > "$WORK/pm3/mrgh" <<'EOF'
#!/usr/bin/env bash
# the merge-rows filter's gh seam: `pr view <n> --json state,headRefOid --jq ...`; PR 5022 answers MERGED, so only its not-merged row keeps it out
case "$3" in
    5020) echo "OPEN 0000000000000000000000000000000000000020" ;;
    5021) echo "MERGED 0000000000000000000000000000000000000021" ;;
    5022) echo "MERGED 0000000000000000000000000000000000000022" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$WORK/pm3/mrgh"
M="$MPM"
mk "$KP-91" "To Do" Medium '[]' '[]' '[]' "pre-merge row, PR still open" "Edit scripts/lib/pm11.sh."
mk "$KP-92" "To Do" Medium '[]' '[]' '[]' "pre-merge row, PR merged on GitHub" "Edit scripts/lib/pm12.sh."
mk "$KP-93" "To Do" Medium '[]' '[]' '[]' "pre-merge row retired by a not-merged row" "Edit scripts/lib/pm13.sh."
M="$M_SAVE"
cat > "$WORK/pm3/status-events.jsonl" <<EOF
{"ts":"t","event":"merge","key":"$KP-91","pr":"5020","head":"0000000000000000000000000000000000000020","contract":"yes","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"$KP-92","pr":"5021","head":"0000000000000000000000000000000000000021","contract":"yes","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"$KP-93","pr":"5022","head":"0000000000000000000000000000000000000022","contract":"yes","result":"pending","stage":"pre-merge"}
{"ts":"t","event":"merge","key":"$KP-93","pr":"5022","head":"0000000000000000000000000000000000000022","result":"not-merged","stage":"merge-failed"}
EOF
MERGE_ROWS_GH="$WORK/pm3/mrgh" NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pm3 bash "$SUT" --classify --top 50 --workers-dir "$WORK/pm3/workers" --workers-from "$WORK/fleet5.json" || exit 1
pm3=$RESULT_OUT
has "a pre-merge row whose PR is still open is not done-pending" "$pm3" "$KP-91${TAB}"
lacks "a pre-merge row whose PR GitHub reports MERGED is done-pending (a kill after the merge keeps the record)" "$pm3" "$KP-92${TAB}"
has "a pre-merge row retired by a not-merged row is not done-pending" "$pm3" "$KP-93${TAB}"

PMG="$WORK/pm-git"; mkdir -p "$PMG"
M="$MPM"
mk HIMMEL-88 "To Do" Medium '[]' '[]' '[]' "only a lookalike key on main" "Edit scripts/lib/pm9.sh."
M="$M_SAVE"
{ git -C "$PMG" init -q -b main && git -C "$PMG" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "fix(x): [HIMMEL-83] a merged slice" \
    && git -C "$PMG" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "fix(x): [HIMMEL-880] a lookalike key"; } \
    || { fail "the main-ref fixture repo could not be created"; printf '\n%d failure(s)\n' "$fails"; exit 1; }
NEXT_DISPATCH_GIT_DIR="$PMG" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmg bash "$SUT" --classify --workers-dir "$WORK/pm-bad/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmg=$RESULT_OUT
lacks "an unreadable status log withholds a candidate whose key has a merge on main" "$pmg" "LOCAL	HIMMEL-83"
has "and names it in one WARN" "$pmg" "# WARN: status-events.jsonl is unreadable: withheld HIMMEL-83 (a merge on main)"
has "while a candidate with no merge on main is still dispatched" "$pmg" "LOCAL	HIMMEL-82"
has "a key whose only main commit cites a lookalike key ([HIMMEL-880]) is not withheld" "$pmg" "LOCAL	HIMMEL-88"
NEXT_DISPATCH_GIT_DIR="$PMG" NEXT_DISPATCH_MAIN_REF=no-such-ref NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmn bash "$SUT" --classify --workers-dir "$WORK/pm-bad/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmn=$RESULT_OUT
lacks "an unreadable status log and a failed git read withholds a candidate (unknown fails closed)" "$pmn" "LOCAL	HIMMEL-82"
has "and the WARN names it" "$(printf '%s\n' "$pmn" | grep '^# WARN')" "HIMMEL-82"
PMS="$WORK/pm-shallow"; git clone -q --depth 1 "file://$PMG" "$PMS" || { fail "the shallow fixture clone could not be created"; printf '\n%d failure(s)\n' "$fails"; exit 1; }
NEXT_DISPATCH_GIT_DIR="$PMS" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pms bash "$SUT" --classify --workers-dir "$WORK/pm-bad/workers" --workers-from "$WORK/fleet5.json" || exit 1
pms=$RESULT_OUT
lacks "a shallow ref with no match withholds a candidate under an unreadable status log (it cannot show absence)" "$pms" "LOCAL	HIMMEL-83"
PMO="$WORK/pm-old"; mkdir -p "$PMO"
{ git -C "$PMO" init -q -b main && GIT_COMMITTER_DATE=2020-01-01T00:00:00Z GIT_AUTHOR_DATE=2020-01-01T00:00:00Z git -C "$PMO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "fix(x): [HIMMEL-880] an old merge"; } \
    || { fail "the stale fixture repo could not be created"; printf '\n%d failure(s)\n' "$fails"; exit 1; }
NEXT_DISPATCH_GIT_DIR="$PMO" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_MIRROR="$MPM" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok pmo bash "$SUT" --classify --workers-dir "$WORK/pm-bad/workers" --workers-from "$WORK/fleet5.json" || exit 1
pmo=$RESULT_OUT
lacks "a ref last updated before the 14-day window withholds a candidate with no match (it cannot show absence)" "$pmo" "LOCAL	HIMMEL-82"

CG="$WORK/cg"; mkdir -p "$CG/core" "$CG/spec"
mkdir -p "$WORK/cg-stub"
cat > "$WORK/cg-stub/index.js" <<'EOF'
const fs = require('fs');
const a = process.argv.slice(2);
const dir = process.env.CG;
fs.appendFileSync(dir + '/calls.log', a.join(' ') + ' (cwd ' + process.cwd() + ')\n');
let mode = '';
try { mode = fs.readFileSync(dir + '/mode', 'utf8').trim(); } catch (e) { /* no mode: answer normally */ }
const opt = (n) => { const i = a.indexOf(n); return i < 0 ? null : a[i + 1]; };
const line = (sub, k) => { try { return fs.readFileSync(dir + '/' + sub + '/' + k, 'utf8').trim(); } catch (e) { return ''; } };
if (a[0] === 'release' && a[1] === 'core-check') {
  if (mode === 'exit3') { console.error('boom'); process.exit(3); }
  if (mode === 'junk') { console.log('this is not a verdict'); process.exit(0); }
  for (const k of a.slice(a.indexOf('--key') + 1)) console.log(line('core', k) || 'NOT-CORE ' + k);
} else if (a[0] === 'release' && a[1] === 'spec-check') {
  if (mode === 'spec3') { console.error('boom'); process.exit(3); }
  let bad = 0;
  for (const k of a.slice(a.indexOf('--mirror') + 2)) { const l = line('spec', k); if (!l.startsWith('SPEC ok')) bad = 1; console.log(l || 'NO-SPEC ' + k); }
  process.exit(bad);
} else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
export CG
newmir cg
for n in 901 902 903 904 905 906; do mk "HIMMEL-$n" "To Do" High '[]' '["v1.0.1"]' '[]' "cg $n" "Edit scripts/lib/cg$n.sh please."; done
printf 'CORE HIMMEL-901 label core\n' > "$CG/core/HIMMEL-901"; printf 'NO-SPEC HIMMEL-901\n' > "$CG/spec/HIMMEL-901"
printf 'CORE HIMMEL-902 label core\n' > "$CG/core/HIMMEL-902"; printf 'SPEC-STALE HIMMEL-902 core paths changed since the spec\n' > "$CG/spec/HIMMEL-902"
printf 'CORE HIMMEL-903 label core\n' > "$CG/core/HIMMEL-903"; printf 'SPEC ok HIMMEL-903 specs/designs/x.md abc123\n' > "$CG/spec/HIMMEL-903"
printf 'BYPASS HIMMEL-904 bug a Bug is not gated\n' > "$CG/core/HIMMEL-904"
printf 'UNKNOWN HIMMEL-906\n' > "$CG/core/HIMMEL-906"
CGM="$M"
cg="$(runcg "$CGM")"
has "(8591) a core To Do ticket with no signed spec prints DESIGN <KEY> NO-SPEC" "$cg" "DESIGN${TAB}HIMMEL-901${TAB}NO-SPEC${TAB}High${TAB}v1.0.1${TAB}cg 901${TAB}files=scripts/lib/cg901.sh"
has "(8591) a SPEC-STALE answer prints DESIGN <KEY> SPEC-STALE" "$cg" "DESIGN${TAB}HIMMEL-902${TAB}SPEC-STALE${TAB}"
lacks "(8591) a core ticket with a signed spec prints no DESIGN row" "$cg" "DESIGN${TAB}HIMMEL-903"
has "(8591) a core ticket with a signed spec lists as a normal row" "$cg" "LOCAL${TAB}HIMMEL-903${TAB}"
lacks "(8591) a BYPASS key prints no DESIGN row" "$cg" "DESIGN${TAB}HIMMEL-904"
has "(8591) a BYPASS key lists as a normal row" "$cg" "LOCAL${TAB}HIMMEL-904${TAB}"
lacks "(8591) a NOT-CORE key prints no DESIGN row" "$cg" "DESIGN${TAB}HIMMEL-905"
has "(8591) a NOT-CORE key lists as a normal row" "$cg" "LOCAL${TAB}HIMMEL-905${TAB}"
lacks "(8591) a ticket with a DESIGN row is not also a dispatch row (no-spec)" "$cg" "LOCAL${TAB}HIMMEL-901"
lacks "(8591) a ticket with a DESIGN row is not also a dispatch row (stale)" "$cg" "LOCAL${TAB}HIMMEL-902"
lacks "(8591) an UNKNOWN key is never listed" "$cg" "HIMMEL-906${TAB}"
cgw="$(runcg "$CGM" --why)"
has "(8591) an UNKNOWN key is withheld with the core-unknown drop" "$cgw" "# drop HIMMEL-906 core-unknown"
[ "$(grep -c 'release core-check' "$CG/calls.log")" -ge 1 ] && pass "(8591) the CLI was asked core-check" || fail "(8591) core-check was never called"
has "(8591) core-check is not told --docs-only" "$(cat "$CG/calls.log")" "release core-check --paths"
lacks "(8591) core-check is not told --docs-only (flag absent)" "$(cat "$CG/calls.log")" "--docs-only"
has "(8591) spec-check asks the core keys only" "$(grep 'release spec-check' "$CG/calls.log")" "HIMMEL-901"
lacks "(8591) spec-check is not asked about a NOT-CORE key" "$(grep 'release spec-check' "$CG/calls.log")" "HIMMEL-905"
has "(8591) the CLI runs from its own checkout" "$(cat "$CG/calls.log")" "(cwd $(cd "$WORK/cg-stub" && pwd -P))"
cgt="$(runcg "$CGM" --top 1)"
[ "$(printf '%s\n' "$cgt" | grep -c "^DESIGN")" = 1 ] && [ "$(printf '%s\n' "$cgt" | grep -c "^LOCAL")" = 0 ] && pass "(8591) a DESIGN row takes a --top slot" || fail "(8591) --top 1 should print exactly the DESIGN row: $cgt"
mk HIMMEL-907 "To Do" Medium '[]' '["v1.0.1"]' '[]' "shares the DESIGN ticket's file" "Edit scripts/lib/cg901.sh please."
cgh="$(runcg "$CGM")"
has "(8591) a DESIGN row holds no files against another candidate" "$cgh" "LOCAL${TAB}HIMMEL-907${TAB}"
rm -f "$CGM/HIMMEL-907.md"

mk HIMMEL-9640 "To Do" High '[]' '["v1.0.1"]' '[]' "cg 9640" "Edit scripts/lib/cg9640.sh please."
sed "s/ACME-/$KP-/g" "$HERE/../../jira/src/release/fixtures/bypass-needs-spec.line" > "$CG/core/$KP-9640"
cgn="$(runcg "$CGM")"
has "(9564) a BYPASS-NEEDS-SPEC answer prints a DESIGN row and keeps the list" "$cgn" "DESIGN${TAB}HIMMEL-9640${TAB}BYPASS-NEEDS-SPEC${TAB}"
has "(9564) ... the fixture's other To Do rows still print, HIMMEL-903 among them" "$cgn" "LOCAL${TAB}HIMMEL-903${TAB}"
lacks "(9564) ... the key is not also a dispatch row" "$cgn" "LOCAL${TAB}HIMMEL-9640"
lacks "(9564) ... no CORE-CHECK-FAILED header" "$cgn" "CORE-CHECK-FAILED"
rm -f "$CGM/HIMMEL-9640.md" "$CG/core/HIMMEL-9640"

mk HIMMEL-908 "To Do" High '[]' '["v1.0.1"]' '[]' "cg 908" "Edit scripts/lib/cg908.sh please."
mk HIMMEL-909 "To Do" High '[]' '["v1.0.1"]' '[]' "cg 909" "Edit scripts/lib/cg909.sh please."
printf 'CORE HIMMEL-908 label core\n' > "$CG/core/HIMMEL-908"; printf 'SPEC-NEEDS-OPERATOR HIMMEL-908 /state/specs/HIMMEL-908-spec.md C-R1-908 O-M1-908\n' > "$CG/spec/HIMMEL-908"
printf 'CORE HIMMEL-909 label core\n' > "$CG/core/HIMMEL-909"; printf 'SPEC-SIGNER-UNKNOWN HIMMEL-909 C-R1-909 release v1.1.3 chain unreadable\n' > "$CG/spec/HIMMEL-909"
cgs="$(ND_WHY=1 runcg "$CGM" --why)"
has "a SPEC-NEEDS-OPERATOR key prints the # drop line naming the governing record" "$cgs" "# drop HIMMEL-908 spec-needs-operator O-M1-908"
lacks "a SPEC-NEEDS-OPERATOR key prints no DESIGN, LOCAL, LOCAL?, CLOUD, RESUME or SERIES row" "$cgs" "HIMMEL-908${TAB}"
has "a SPEC-SIGNER-UNKNOWN key prints the # drop line naming the why" "$cgs" "# drop HIMMEL-909 spec-signer-unknown release v1.1.3 chain unreadable"
lacks "a SPEC-SIGNER-UNKNOWN key prints no row of any kind" "$cgs" "HIMMEL-909${TAB}"
lacks "the new spec-check verbs are no CORE-CHECK-FAILED" "$cgs" "CORE-CHECK-FAILED"
has "the other To Do rows still print beside the dropped keys" "$cgs" "LOCAL${TAB}HIMMEL-903${TAB}"
cgst="$(runcg "$CGM" --top 2)"
[ "$(printf '%s\n' "$cgst" | grep -c "^DESIGN")" = 2 ] && pass "a dropped SPEC-NEEDS-OPERATOR or SPEC-SIGNER-UNKNOWN key takes no --top slot" || fail "--top 2 should print the two DESIGN rows: $cgst"
for sk in 908 909; do
    case "$sk" in
        908) what="naming the governing record"; exp="needs the operator's own signature (O-M1-908)" ;;
        *) what="with signer records unreadable and the why"; exp='signer records unreadable: release v1.1.3 chain unreadable' ;;
    esac
    has "--why-ticket on the $sk key prints GATE core-no-spec $what" "$(runcg "$CGM" --why-ticket "HIMMEL-$sk")" "GATE HIMMEL-$sk core-no-spec: $exp"
done
rm -f "$CGM/HIMMEL-908.md" "$CGM/HIMMEL-909.md" "$CG/core/HIMMEL-908" "$CG/core/HIMMEL-909" "$CG/spec/HIMMEL-908" "$CG/spec/HIMMEL-909"

mk HIMMEL-9477 "To Do" High '[]' '["v1.0.1"]' '[]' "cg 9477" "Edit scripts/lib/cg9477.sh please."
printf 'CORE HIMMEL-9477 label core\n' > "$CG/core/HIMMEL-9477"
n=0
while IFS=$'\t' read -r want line; do
    n=$((n + 1)); printf '%s\n' "$line" > "$CG/spec/HIMMEL-9477"
    o="$(ND_WHY=1 runcg "$CGM" --why)"
    case "$want" in
        none) exp='# WARN CORE-CHECK-FAILED spec-check printed no parseable line for HIMMEL-9477' ;;
        'SPEC ok '*) exp="LOCAL${TAB}HIMMEL-9477${TAB}" ;;
        SPEC-STALE\ *|NO-SPEC\ *) exp="DESIGN${TAB}HIMMEL-9477${TAB}${want%% *}${TAB}" ;;
        SPEC-NEEDS-OPERATOR\ *) exp="# drop HIMMEL-9477 spec-needs-operator ${want#* governing=}" ;;
        SPEC-SIGNER-UNKNOWN\ *) exp="# drop HIMMEL-9477 spec-signer-unknown ${want#* why=}" ;;
        *) exp="no such answer: $want" ;;
    esac
    has "fixture line $n parses to its answer: $want" "$o" "$exp"
done < <(sed "s/@@KP@@/$KP/g" "$HERE/fixtures/spec-check-lines.txt")
[ "$n" -ge 11 ] && pass "every line of fixtures/spec-check-lines.txt parses to its expected answer, the spaced path included; a cut line is no answer ($n lines)" \
    || fail "the fixture held $n lines, want at least 11"
rm -f "$CGM/HIMMEL-9477.md" "$CG/core/HIMMEL-9477" "$CG/spec/HIMMEL-9477"

for how in missing exit3 junk spec3; do
    : > "$CG/calls.log"; rm -f "$CG/mode"
    cg_cli="$WORK/cg-stub/index.js"
    case "$how" in
        missing) cg_cli="$WORK/no-such-cli.js" ;;
        *) printf '%s\n' "$how" > "$CG/mode" ;;
    esac
    cgf="$(runcg_with_cli "$cg_cli" "$CGM")" || exit 1
    has "(8591) a CLI that cannot run ($how) prints CORE-CHECK-FAILED" "$cgf" "# WARN CORE-CHECK-FAILED"
    [ "$(printf '%s\n' "$cgf" | grep -c "CORE-CHECK-FAILED")" = 1 ] && pass "(8591) ($how) exactly one CORE-CHECK-FAILED header" || fail "(8591) ($how) CORE-CHECK-FAILED header count is not 1"
    lacks "(8591) a CLI that cannot run ($how) lists no To Do row" "$cgf" "LOCAL${TAB}HIMMEL-905"
    lacks "(8591) a CLI that cannot run ($how) prints no DESIGN row" "$cgf" "DESIGN${TAB}"
    lacks "(8591) a CLI that cannot run ($how) lists no normal row at all" "$cgf" "LOCAL${TAB}"
done
rm -f "$CG/mode"

: > "$CG/calls.log"
runcg "$CGM" --resume-only > /dev/null
[ ! -s "$CG/calls.log" ] && pass "(8591) --resume-only never calls the CLI" || fail "(8591) --resume-only called the CLI: $(cat "$CG/calls.log")"

# shellcheck source=scripts/handover/chief-kit/tests/permanent-core-gate.sh
. "$HERE/tests/permanent-core-gate.sh" || exit 1
check_permanent_core_gate "$CGM" || exit 1

RG_DOC="$WORK/HIMMEL-9500-N9500-resume-RESUME.md"
printf '# resume doc\n\n## Results\n- 10:00 LIVE - go\n' > "$RG_DOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N9500"}]}\n' "$RG_DOC" > "$WORK/fleet-rg.json"
seed HIMMEL-9500 N9500 "$RG_DOC" scripts/rg/unrelated-a.sh scripts/rg/unrelated-b.sh
printf '4300\tfix(x): [HIMMEL-70] merged\tfix/himmel-70-m\n' > "$MERGED_TSV"
printf '4243\tfix(x): [HIMMEL-7] already started\tfix/himmel-7-started\n' > "$PRS_TSV"
rg_out="$(NEXT_DISPATCH_MIRROR="$M5" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --no-classify --workers-from "$WORK/fleet-rg.json" 2>"$WORK/rg.err")"
lacks "I13 a live worker whose rows sit on files no candidate names yields no 'its files are unknown' line" "$(cat "$WORK/rg.err")" "its files are unknown"
lacks "I13 ... and the header does not say the live workers are unknown" "$rg_out" "live workers unknown"
has "I13 ... a RESUME row is not withheld" "$rg_out" "RESUME	HIMMEL-50"
has "I13 ... a To Do row is listed" "$rg_out" "HIMMEL-56	"
NEXT_DISPATCH_MIRROR="$WORK/m6/HIMMEL" NEXT_DISPATCH_GH_CMD="$WORK/gh" require_ok rg6 bash "$SUT" --resume-only --workers-from "$WORK/fleet-rg.json" || exit 1
rg6=$RESULT_OUT
has "I13 ... an IN CI row (a merged PR, no worker) is not withheld" "$rg6" "MERGED-NOT-CLOSED	HIMMEL-70"
rgf="$(NEXT_DISPATCH_JIRA_CMD="$WORK/jira-live" LIVE_STATUS="In Progress" runl 1 "$FAM" "$WORK/fleet-rg.json")"
has "I13 ... a series-family row is not withheld" "$rgf" "SERIES FAMILY docs/handover HIMMEL-870,HIMMEL-871"
: > "$MERGED_TSV"
printf '4242\tfix(x): an outside change to a held file\tcontributor/pr-held\ttrue\t2026-01-01T00:00:00Z\n4243\tfix(x): [HIMMEL-7] already started\tfix/himmel-7-started\n4244\tfix(x): [HIMMEL-52] in review\tfix/himmel-52-y\n' > "$PRS_TSV"

printf '4242\tfix(x): an outside change to a held file\tcontributor/pr-held\ttrue\t2026-01-01T00:00:00Z\n4243\tfix(x): [HIMMEL-7] already started\tfix/himmel-7-started\n4244\tfix(x): [HIMMEL-52] in review\tfix/himmel-52-y\n' > "$PRS_TSV"

M9="$WORK/m9181/HIMMEL"; mkdir -p "$M9"; cp "$fixture_mirror.versions.tsv" "$WORK/m9181/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$M9"
for n in 1 2 3 4 5 6 7 8 9; do mk "HIMMEL-970$n" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "orphan $n" "Edit scripts/lib/o9181-$n.sh."; done
for n in 1 2 3; do mk "HIMMEL-971$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "startable $n" "Edit scripts/lib/s9181-$n.sh."; done
M="$M_SAVE"
D9181="$WORK/chief-9181.md"; printf '# chief\n\n## Live state\npriority:\n' > "$D9181"
run9181() { NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --workers-from "$WORK/fleet5.json" --doc "$D9181" "$@" 2>/dev/null; }
w9="$(run9181 --why)"
w9keys="$(printf '%s\n' "$w9" | grep -E '^(LOCAL|CLOUD)' | cut -f2 | sort | paste -sd, -)"
[ "$w9keys" = "HIMMEL-9711,HIMMEL-9712,HIMMEL-9713" ] && pass "9181: --doc --why lists the startable To Do rows though nine RESUME rows come first" || fail "9181: --why listed '$w9keys'"
pool9="$(run9181 --priority-pool-only --top 50 | grep -E '^(LOCAL|CLOUD)' | cut -f2 | sort | paste -sd, -)"
[ "$w9keys" = "$pool9" ] && pass "9181: --why lists the keys the waiter's pool pass counts" || fail "9181: --why '$w9keys' vs the pool pass '$pool9'"
for k in HIMMEL-9711 HIMMEL-9712 HIMMEL-9713; do has "9181: --why gives a reason for $k" "$w9" "# why $k listed LOCAL tier 4"; done
w9t="$(run9181 --why --top 2 | grep -E '^(LOCAL|CLOUD)' | grep -c .)"
[ "$w9t" = 1 ] && pass "9181: an explicit --top is still the cap (two slots: one RESUME row, one To Do row)" || fail "9181: --why --top 2 listed $w9t To Do rows"

M91="$WORK/m91/HIMMEL"; mkdir -p "$M91" "$WORK/s91/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m91/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$M91"
BODY_RUNS='Impact
An adopter on the Mac could be billed for runs they never asked for.
Plan
1. On the Mac, in the checkout on fix/himmel-1-opt-in, run bash scripts/luna/graphmap-cadence.sh arm --ast-only.
2. Run bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed --dry-run.
3. Run bash scripts/himmel-doctor.sh --only C88.
Agent detail
Run by the chief, not the PR worker. Code: scripts/luna/graphmap-cadence.sh, scripts/himmel-doctor.sh (C88).'
mk HIMMEL-9601 "To Do" Medium '[]' '["v1.0.1"]' '[]' "only runs the doctor" "$BODY_RUNS"
mk HIMMEL-9602 "To Do" Medium '[]' '["v1.0.1"]' '[]' "runs a script that crashes" "Run bash scripts/himmel-doctor.sh --only C88 and it crashes on the Mac."
mk HIMMEL-9603 "To Do" Medium '[]' '["v1.0.1"]' '[]' "runs it and edits it" "Run scripts/himmel-doctor.sh, then edit scripts/himmel-doctor.sh to add the check."
mk HIMMEL-9604 "To Do" Medium '[]' '["v1.0.1"]' '[]' "held path only in a comment" "$(cat <<'MARKDOWN'
Edit scripts/lib/nd91-own1.sh.

DoD
- the row is green

Proof
- a RED row

## Comments

### a — 2026-11-01

An old slice edited scripts/himmel-doctor.sh.
MARKDOWN
)"
mk HIMMEL-9605 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a Files line narrows the prose" "The doctor at scripts/himmel-doctor.sh shows this.
Files: scripts/lib/nd91-own2.sh"
mk HIMMEL-9606 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a Writes line names the held file" "Context first.
> **Writes:** scripts/himmel-doctor.sh"
mk HIMMEL-9607 "To Do" Medium '[]' '["v1.0.1"]' '[]' "a plain description names the held file" "The doctor misreads C88 in scripts/himmel-doctor.sh."
mk HIMMEL-9608 "To Do" Medium '[]' '["v1.0.1"]' '[]' "paths only in comments" "$(cat <<'MARKDOWN'
Nothing about files here.

DoD
- the row is green

Proof
- a RED row that fails before the change

## Comments

### a — 2026-11-01

Maybe scripts/lib/nd91-comment.sh.
MARKDOWN
)"
mk HIMMEL-9609 "To Do" Medium '[]' '["v1.0.1"]' '[]' "no path anywhere" "Make the thing better."
mk HIMMEL-9610 "To Do" Medium '[]' '["v1.0.1"]' '[]' "says it writes no code" "A live proof on the station. No code change is expected."
BODY_SLICE='Plan
1. Teach scripts/handover/merge-on-green.sh the repair.
2. The station first run.'
mk HIMMEL-9611 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "partly merged, the remainder needs no code" "$BODY_SLICE"
mk HIMMEL-9612 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "the remainder really edits a held file" "Plan
1. Edit scripts/lib/nd91-done.sh."
mk HIMMEL-9613 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "the remainder edits a registered file" "Plan
1. Edit scripts/lib/nd91-done2.sh."
mk HIMMEL-9614 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "the remainder is vague" "Plan
1. Edit scripts/handover/merge-on-green.sh."
mk HIMMEL-9615 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "an older missing remainder" "Edit scripts/lib/nd91-h1.sh."
mk HIMMEL-9616 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "a newer missing remainder" "Edit scripts/lib/nd91-h2.sh."
mk HIMMEL-9617 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "an older missing remainder, the newer hands off" "Edit scripts/lib/nd91-h3.sh."
mk $KP-9618 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "in work, nothing named" "Keep the thing going."
mk HIMMEL-9619 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "an older remainder, the newer hands off" "Edit scripts/lib/nd91-h4.sh."
M="$M_SAVE"
printf 'Remaining: S7 (the chief-run station first run on live state, no code).\n' > "$PR_BODY_DIR/9611"
printf 'Remaining: edit scripts/lib/nd91-rem.sh for the last case.\n' > "$PR_BODY_DIR/9612"
printf 'Remaining: edit scripts/lib/nd91-rem2.sh for the last case.\n' > "$PR_BODY_DIR/9613"
printf 'Remaining: the rest of it.\n' > "$PR_BODY_DIR/9614"
printf 'Merged the first slice.\n' > "$PR_BODY_DIR/9615"
printf 'Remaining: only a clean live shift, no code.\n' > "$PR_BODY_DIR/9625"
printf 'Remaining: an old half, no code.\n' > "$PR_BODY_DIR/9616"
printf 'Merged the last slice.\n' > "$PR_BODY_DIR/9626"
printf 'Merged the first slice.\n' > "$PR_BODY_DIR/9617"
printf 'Remaining: edit scripts/himmel-doctor.sh.\n' > "$PR_BODY_DIR/9619"
printf '## Ticket coverage\n- the rest: deferred → HIMMEL-9998\n' > "$PR_BODY_DIR/9629"
printf '## Ticket coverage\n- the rest: deferred → HIMMEL-9999\n' > "$PR_BODY_DIR/9627"
: > "$WORK/s91/status-events.jsonl"
for row in 9611:9611 9612:9612 9613:9613 9614:9614 9615:9615 9615:9625 9616:9616 9616:9626 9617:9617 9617:9627 9619:9619 9619:9629; do
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","contract":"no","result":"noop"}\n' "${row%%:*}" "${row#*:}" >> "$WORK/s91/status-events.jsonl"
done
printf 'scripts/himmel-doctor.sh\nscripts/handover/merge-on-green.sh\nscripts/lib/nd91-rem.sh\n' > "$WORK/held91.txt"
: > "$WORK/N91-holder.md"
seed HIMMEL-9700 N91 "$WORK/N91-holder.md" scripts/lib/nd91-rem2.sh
run91() { NEXT_DISPATCH_MIRROR="$M91" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" bash "$SUT" --classify --top 60 --held "$WORK/held91.txt" --workers-dir "$WORK/s91/workers" --workers-from "$WORK/fleet5.json" "$@" 2>/dev/null; }
r91="$(run91 --why --dispositions)"
row91() { printf '%s\n' "$r91" | grep -E "^(# )?$1[[:space:]]HIMMEL-$2[[:space:]:]" || true; }
has "a ticket that only runs himmel-doctor.sh is not dropped when another worker holds it" "$r91" "LOCAL	HIMMEL-9601	"
has "and its row names no file" "$(row91 LOCAL 9601)" "files=-"
lacks "and no collision is recorded for it" "$r91" "# drop HIMMEL-9601 collision"
has "--why names the paths it only reads" "$(row91 scope 9601)" "reads=scripts/luna/graphmap-cadence.sh,scripts/himmel-doctor.sh"
has "a run path that is reported broken still overlaps" "$r91" "# overlap HIMMEL-9602 scripts/himmel-doctor.sh with "
has "a run path the same ticket edits still overlaps" "$r91" "# overlap HIMMEL-9603 scripts/himmel-doctor.sh with "
has "a path named only in a comment holds nothing" "$r91" "LOCAL	HIMMEL-9604	"
has "and the description's own path is its scope" "$(row91 LOCAL 9604)" "files=scripts/lib/nd91-own1.sh"
has "a Files: line is the scope, not the prose around it" "$(row91 LOCAL 9605)" "files=scripts/lib/nd91-own2.sh"
has "--why names the Files: line as the source" "$(row91 scope 9605)" "Files: line"
has "a Writes: line naming a held file prints an overlap" "$r91" "# overlap HIMMEL-9606 scripts/himmel-doctor.sh with "
has "--why names the Writes: line as the source" "$(row91 overlap 9606)" "(from Writes: line)"
has "a description naming a held file prints an overlap" "$r91" "# overlap HIMMEL-9607 scripts/himmel-doctor.sh with "
has "--why names the description as the source" "$(row91 overlap 9607)" "(from description)"
has "a ticket with paths only in comments is listed" "$r91" "LOCAL	$KP-9608	"
has "and its scope is unknown" "$(row91 LOCAL 9608)" "files=?"
lacks "and it carries no proof field" "$(row91 LOCAL 9608)" "	proof"
lacks "and it has no overlap line" "$r91" "# overlap $KP-9608 "
lacks "and no drop names it" "$r91" "# drop $KP-9608 "
has "a ticket with no path anywhere is listed" "$r91" "LOCAL	$KP-9609	"
has "and its scope is unknown too" "$(row91 LOCAL 9609)" "files=?"
has "a ticket that says it writes no code stays listed" "$(row91 LOCAL 9610)" "files=-"
has "an in-work ticket with no readable scope is a RESUME row" "$r91" "RESUME	$KP-9618	"
has "and its scope is unknown" "$(row91 RESUME 9618)" "files=?"
lacks "and no chief question is raised for it" "$r91" "NEEDS-CHIEF-NOTE $KP-9618"
has "a newer hand-off supersedes an older remainder" "$r91" "HANDED-OFF HIMMEL-9619: remainder on HIMMEL-9998"
lacks "and the older remainder holds no file" "$r91" "RESUME-HELD HIMMEL-9619"
has "--resume-only still counts it as an orphan, dispatching nothing" "$(run91 --resume-only)" "RESUME	HIMMEL-9618	"
lacks "no row prints the words no readable scope" "$r91" "no readable scope"
r91why="$(run91 --top 1 --why)" || exit 1
lacks "--why prints none either" "$r91why" "no readable scope"
has "--why says the scope of $KP-9608 is unknown" "$(row91 scope 9608)" "# scope $KP-9608 unknown"
has "a partly merged ticket whose remainder needs no code is not dropped on a path only its finished slice names" "$r91" "RESUME	HIMMEL-9611	"
lacks "and it is no RESUME-HELD row" "$r91" "RESUME-HELD HIMMEL-9611"
has "and its row names no file" "$(row91 RESUME 9611)" "files=-"
has "a ticket whose remainder really edits a held file is offered as RESUME with an overlap line" "$r91" "# overlap HIMMEL-9612 scripts/lib/nd91-rem.sh with held list"
has "and it is still a RESUME row" "$r91" "RESUME	HIMMEL-9612	"
has "--why names the remainder as the source of the overlapping path" "$(row91 overlap 9612)" "(from remainder of PR #9612)"
has "a remainder naming no path and no no-code signal falls back to the description, never free (overlap line)" "$r91" "# overlap HIMMEL-9614 scripts/handover/merge-on-green.sh with held list"
has "a newer clear remainder is not overridden by an older missing one" "$r91" "RESUME	HIMMEL-9615	"
lacks "and no chief note is asked for" "$r91" "NEEDS-CHIEF-NOTE HIMMEL-9615"
has "and the row names only the newer slice" "$(row91 RESUME 9615)" "partial=PR #9625 merged, Remaining: only a clean live shift, no code."
lacks "and not the older one" "$(row91 RESUME 9615)" "PR #9615"
has "a missing remainder newer than the clear one still asks the chief" "$r91" "NEEDS-CHIEF-NOTE HIMMEL-9616: merged PR #9626 has no Remaining: line"
lacks "and the question names only the newer PR" "$(row91 NEEDS-CHIEF-NOTE 9616)" "#9616"
has "a newer hand-off supersedes an older missing remainder" "$r91" "HANDED-OFF HIMMEL-9617: remainder on HIMMEL-9999"
quiet91="$(run91)"
lacks "without --why no scope line is printed" "$quiet91" "# scope "

MP="$WORK/m9848/HIMMEL"; mkdir -p "$MP" "$WORK/s9848/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m9848/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$MP"
NOWRITE='Writes: none (chief-run proof, no code)'
mk HIMMEL-9851 "To Do" Medium '[]' '["v1.0.1"]' '[]' "R1 no-write line, a path in the Why" "Why: the wait in scripts/handover/chief-kit/tick.sh needs a live proof.
$NOWRITE"
mk HIMMEL-9852 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "R2 remainder needs no code" "Edit scripts/lib/p9848-b.sh."
mk HIMMEL-9853 "To Do" Medium '[]' '["v1.0.1"]' '[]' "R3 prose says no code, no path" "A live check on the station, no code is expected."
mk HIMMEL-9854 "To Do" Medium '[]' '["v1.0.1"]' '[]' "R4 a pathed Writes line wins" "$NOWRITE
Writes: scripts/lib/p9848-a.sh"
mk HIMMEL-9855 "To Do" Medium '[]' '["v1.0.1"]' '[]' "R5 hook class, no-write line" "$NOWRITE"
mk HIMMEL-9856 "To Do" Medium '[]' '["v1.0.1"]' '[]' "R6 a pathed Files line does not clear it" "$NOWRITE
Files: scripts/lib/p9848-d.sh"
mk HIMMEL-9857 "In Progress" Medium '[]' '["v1.0.1"]' '[]' "R7 a pathed remainder clears it" "$NOWRITE"
mk HIMMEL-9858 "IN CI" Medium '[]' '[]' '[]' "R5 merged, no-write line" "$NOWRITE"
M="$M_SAVE"
printf 'Remaining: S7 (the chief-run station first run on live state, no code).\n' > "$PR_BODY_DIR/9852"
printf 'Remaining: edit scripts/lib/p9848-c.sh for the last slice.\n' > "$PR_BODY_DIR/9857"
: > "$WORK/s9848/status-events.jsonl"
for n in 9852 9857; do
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","contract":"no","result":"noop"}\n' "$n" "$n" >> "$WORK/s9848/status-events.jsonl"
done
cat > "$WORK/classify-p" <<'EOF'
#!/usr/bin/env bash
for k in "$@"; do
    case "$k" in
        HIMMEL-9855) printf '%s\tHOOK-BYPASS\tstub\n' "$k" ;;
        *) printf '%s\tLOCAL-NATIVE\tstub\n' "$k" ;;
    esac
done
EOF
chmod +x "$WORK/classify-p"
P_PRS="$(cat "$PRS_TSV")" || exit 1
P_MERGED="$(cat "$MERGED_TSV")" || exit 1
: > "$PRS_TSV"
printf '4358\tfix(x): [HIMMEL-9858] merged\tfix/himmel-9858-m\n' > "$MERGED_TSV"
runp() { NEXT_DISPATCH_MIRROR="$MP" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-p" bash "$SUT" --classify --top 20 --workers-dir "$WORK/s9848/workers" --workers-from "$WORK/fleet5.json" "$@" 2>/dev/null; }
rp="$(runp --why)"
prow() { local kind="$1" num="$2"; printf '%s\n' "$rp" | grep -E "^(# )?${kind}[[:space:]]HIMMEL-${num}[[:space:]:]" || true; }
lastf() { printf '%s\n' "$1" | awk -F'\t' '{print $NF}'; }
[ "$(lastf "$(prow LOCAL 9851)")" = proof ] && pass "R1: a no-write Writes line lists the ticket with proof as its last field" || fail "R1: last field of '$(prow LOCAL 9851)'"
has "R1: and column 0 is LOCAL with no file" "$(prow LOCAL 9851)" "files=-"
has "R1: --why names the nowrite scope" "$rp" "# scope HIMMEL-9851 Writes: line nowrite: -"
[ "$(lastf "$(prow RESUME 9852)")" = proof ] && pass "R2: a RESUME row whose remainder needs no code ends in proof" || fail "R2: last field of '$(prow RESUME 9852)'"
has "R3: prose saying no code with no path still lists with no file" "$(prow LOCAL 9853)" "files=-"
lacks "R3: and carries no proof field" "$(prow LOCAL 9853)" "proof"
has "R4: a pathed Writes line wins" "$(prow LOCAL 9854)" "files=scripts/lib/p9848-a.sh"
lacks "R4: and carries no proof field" "$(prow LOCAL 9854)" "proof"
[ "$(lastf "$(prow LOCAL 9855)")" = proof ] && pass "R5: a HOOK-BYPASS ticket with a no-write line ends in proof" || fail "R5: last field of '$(prow LOCAL 9855)'"
lacks "R5: and carries no hook field" "$(prow LOCAL 9855)" "	hook"
has "R5: the merged ticket is MERGED-NOT-CLOSED" "$rp" "MERGED-NOT-CLOSED	HIMMEL-9858"
lacks "R5: and carries no proof field" "$(prow MERGED-NOT-CLOSED 9858)" "proof"
has "R6: a pathed Files line does not clear the tag (no file)" "$(prow LOCAL 9856)" "files=-"
[ "$(lastf "$(prow LOCAL 9856)")" = proof ] && pass "R6: and the row ends in proof" || fail "R6: last field of '$(prow LOCAL 9856)'"
has "R7: a pathed remainder names its file" "$(prow RESUME 9857)" "files=scripts/lib/p9848-c.sh"
lacks "R7: and carries no proof field" "$(prow RESUME 9857)" "	proof"
rpp="$(runp --dispositions --priority-pool-only)"
has "R5: pool-only lists the proof ticket as LOCAL in its disposition line" "$rpp" "# disposition HIMMEL-9851 listed LOCAL"
has "R5: and its no-path control the same" "$rpp" "# disposition HIMMEL-9853 listed LOCAL"
rp="$rpp"
has "R5: and column 0 is LOCAL for the proof row" "$(prow LOCAL 9851)" "files=-"

MU="$WORK/m10199/HIMMEL"; mkdir -p "$MU" "$WORK/s10199/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m10199/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$MU"
for n in 10301 10302 10303 10304 10305 10306 10307 10311 10313 10314 10315; do
    mk "HIMMEL-$n" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "U row $n" "Edit scripts/lib/p10199-$n.sh."
done
M="$M_SAVE"
printf 'Remaining: S1 (N6265, held after N6235), S3 (chief-run).\n' > "$PR_BODY_DIR/10301"
printf 'Remaining: S1 wires the flag\nRemaining: S3 (chief-run)\n' > "$PR_BODY_DIR/10302"
cat > "$PR_BODY_DIR/10303" <<'EOF'
## Ticket coverage

- spec-r1-U1: done
- spec-r1-U2: done
- spec-r1-U3: done
- spec-r1-U4: done
- spec-r1-U5: done
- plan-r1-U1: done
- plan-r1-U2: done
- plan-r1-U3: done
- plan-r1-U4: done
- The listing change in next-dispatchable.sh (S1): done
- DoD: the pool listing shows the open tickets as PROOF rows (S3): owed → chief by 2026-11-28
- DoD: one wave of proof workers closes at least half (S3, operator closes): owed → operator by 2026-11-28

Remaining: S3 (chief-run, no code)
EOF
printf 'Remaining: only a clean live shift, no code.\n' > "$PR_BODY_DIR/10304"
printf 'Remaining: S3 (chief-run, no code)\n\n## Ticket coverage\n\n- VM row 1, a worker merges a throwaway PR: owed → chief by 2026-11-20\n' > "$PR_BODY_DIR/10305"
printf '## Ticket coverage\n\n- wire the flag: deferred → HIMMEL-10306 later\n\nRemaining: S3 (chief-run)\n' > "$PR_BODY_DIR/10306"
printf 'Remaining: run bash scripts/lib/p10199-c.sh once on the station.\n' > "$PR_BODY_DIR/10307"
printf 'Remaining: S3 (chief-run, no code)\n' > "$PR_BODY_DIR/10311"
printf 'Remaining: edit scripts/lib/p10199-d.sh\n' > "$PR_BODY_DIR/10312"
printf 'Remaining: S3 (chief-run, S4 verify the VM row), S5 (chief-run)\n' > "$PR_BODY_DIR/10313"
printf 'Remaining: S3 (chief-run; S4 verify the VM row); S5 (chief-run)\n' > "$PR_BODY_DIR/10314"
printf 'Remaining: S3 (chief-run); S4 wires the flag\n' > "$PR_BODY_DIR/10315"
: > "$WORK/s10199/status-events.jsonl"
for pair in 10301:10301 10302:10302 10303:10303 10304:10304 10305:10305 10306:10306 10307:10307 10311:10311 10311:10312 10313:10313 10314:10314 10315:10315; do
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","contract":"no","result":"noop"}\n' "${pair%%:*}" "${pair##*:}" >> "$WORK/s10199/status-events.jsonl"
done
runu() { NEXT_DISPATCH_MIRROR="$MU" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-p" bash "${U_SUT:-$SUT}" --classify --top 20 --workers-dir "$WORK/s10199/workers" --workers-from "$WORK/fleet5.json"; }
require_ok rp runu || exit 1
rp=$RESULT_OUT
for n in 10301 10302; do
    has "U1/U2 ($n): a mixed code and chief-run remainder is a RESUME row" "$rp" "RESUME	HIMMEL-$n	"
    has "U1/U2 ($n): and keeps the description's file" "$(prow RESUME "$n")" "files=scripts/lib/p10199-$n.sh"
    [ "$(lastf "$(prow RESUME "$n")")" != proof ] && pass "U1/U2 ($n): and is not tagged proof" || fail "U1/U2 ($n): tagged proof: '$(prow RESUME "$n")'"
done
for n in 10303 10304 10305 10313 10314; do
    case "$(lastf "$(prow RESUME "$n")")" in proof|proof-staging=*) u_proof=1 ;; *) u_proof=0 ;; esac
    [ "$u_proof" = 1 ] && pass "U3/U4/U5/U13/U14 ($n): a remainder whose every slice writes nothing ends in proof" || fail "U3/U4/U5/U13/U14 ($n): last field of '$(prow RESUME "$n")'"
done
[ "$(lastf "$(row91 RESUME 9615)")" = proof ] && pass "U4: the PR 9625 remainder (a clean live shift, no code) ends in proof" || fail "U4: last field of '$(row91 RESUME 9615)'"
for n in 10306 10315; do
    has "U6/U14 ($n): a code slice beside a chief-run one keeps the description's file" "$(prow RESUME "$n")" "files=scripts/lib/p10199-$n.sh"
    [ "$(lastf "$(prow RESUME "$n")")" != proof ] && pass "U6/U14 ($n): and is not tagged proof" || fail "U6/U14 ($n): tagged proof: '$(prow RESUME "$n")'"
done
has "U7: a pathless remainder that only runs a script keeps the description's write file" "$(prow RESUME 10307)" "files=scripts/lib/p10199-10307.sh"
has "U11: a newer code remainder supersedes an older no-write one" "$(prow RESUME 10311)" "files=scripts/lib/p10199-d.sh"
[ "$(lastf "$(prow RESUME 10311)")" != proof ] && pass "U11: and is not tagged proof" || fail "U11: tagged proof: '$(prow RESUME 10311)'"
U12="$WORK/u12"; mkdir -p "$U12/scripts/handover/chief-kit" "$U12/scripts/lib"
for u12_f in "$HERE"/*; do [ ! -f "$u12_f" ] || cp "$u12_f" "$U12/scripts/handover/chief-kit/"; done
for u12_f in "$HERE"/../../lib/*; do [ ! -f "$u12_f" ] || cp "$u12_f" "$U12/scripts/lib/"; done
rm -f "$U12/scripts/lib/pr_remainder.py"
u12_err="$(U_SUT="$U12/scripts/handover/chief-kit/next-dispatchable.sh" runu 2>&1 >/dev/null)"; u12_rc=$?
[ "$u12_rc" = 3 ] && pass "U12: a pr_remainder.py that cannot be loaded exits 3" || fail "U12: a pr_remainder.py that cannot be loaded exits 3 (rc $u12_rc)"
has "U12: and says so on stderr" "$u12_err" "# next-dispatchable: pr_remainder.py unreadable ("

DOD_9556='- A grouping table of the denials, each group marked allowed or kept, with the reason.
- In a VM session, a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal.
- In a VM session, a kept-refused shape still refuses.
- docs/setup/settings-template.json carries the change.'
PROOF_9556='RED then GREEN on the DoD rows. A settings-template row in the existing settings suite fails on main at the base and passes at the head once docs/setup/settings-template.json carries the allowed shapes. The grouping table (each group marked allowed or kept, with its reason) is in the PR. The two VM rows are run on a test VM with the exact commands the PR lists: a worker merges a throwaway trust-path PR on a valid go.sh GO file with no classifier refusal, and one kept-refused shape still refuses.'
MSG="$WORK/m10203/HIMMEL"; mkdir -p "$MSG" "$WORK/s10203/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m10203/HIMMEL.versions.tsv"
mkps() {
    local m_save="$M"; M="$MSG"
    MK_BARE=1 mk "$1" "$2" Medium '[]' '["v1.0.1"]' '[]' "S row $1" "$(printf '%s\n\nDoD\n%s\n\nProof\n%s\n%s' "$3" "$4" "$5" "${6:-}")"
    M="$m_save"
}
mkps HIMMEL-10401 "To Do" "Writes: none (chief-run proof, no code)" "$DOD_9556" "$PROOF_9556"
mkps HIMMEL-10402 "To Do" "Writes: none (chief-run proof, no code)" "$DOD_9556" "$PROOF_9556" "Staging: gh-token, bypass-launch"
mkps HIMMEL-10403 "In Progress" "Edit scripts/lib/p10203-s10.sh." "$DOD_9556" "$PROOF_9556"
mkps HIMMEL-10404 "In Progress" "Edit scripts/lib/p10203-s4.sh." "$DOD_9556" "$PROOF_9556" "Staging: none"
mkps HIMMEL-10405 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A Go code style row and a note to pat the cache."
mkps HIMMEL-10406 "In Progress" "Edit scripts/lib/p10203-a.sh." "$DOD_9556" "$PROOF_9556"
mkps HIMMEL-10407 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A RED row that fails before the change."
s13=0
for pair in 'a guest gh token on the VM|gh-token' 'a PAT for the bot|gh-token' 'relaunch with READ_SECRETS_OK=1|read-secrets' 'the TOTP from the seed|read-secrets' \
            'a bypass-queue launch|bypass-launch' 'an operator go code|go-code' 'the operator approves the command|operator-step' 'real credentials on the guest|guest-credential'; do
    s13=$((s13 + 1)); mkps "HIMMEL-1042$s13" "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "Run it with ${pair%%|*}."
done
mkps HIMMEL-10408 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A RED row that fails before the change." "Staging: sudoedit the config, rotate the key"
mkps HIMMEL-10409 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "The operator approves the run." "Staging: rotate the key"
mkps HIMMEL-10431 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A pat on the back and Go file names."
mkps HIMMEL-10432 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A Go code review and pat the cache."
mkps $KP-10440 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "Run it on a fresh test VM."
mkps $KP-10441 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "There is no VM for this; run it on the station."
printf 'Remaining: S3 (chief-run, no code)\n' > "$PR_BODY_DIR/10403"
printf 'Remaining: S3 (chief-run, no code)\n\n## Ticket coverage\n\n- a throwaway PR run: owed → chief by 2026-11-25\n' > "$PR_BODY_DIR/10404"
printf '## Ticket coverage\n\n- a throwaway PR run: owed → chief by 2026-11-25\n' > "$PR_BODY_DIR/10406"
printf 'Remaining: edit scripts/lib/p10203-a.sh\n' > "$PR_BODY_DIR/10416"
: > "$WORK/s10203/status-events.jsonl"
for pair in 10403:10403 10404:10404 10406:10406 10406:10416; do
    printf '{"ts":"t","event":"merge","key":"HIMMEL-%s","pr":"%s","contract":"no","result":"noop"}\n' "${pair%%:*}" "${pair##*:}" >> "$WORK/s10203/status-events.jsonl"
done
runst() { NEXT_DISPATCH_MIRROR="$MSG" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-p" bash "$SUT" --classify --top 40 --workers-dir "$WORK/s10203/workers" --workers-from "$WORK/fleet5.json" "$@"; }
rp=$(runst --why) || { fail "could not read the proof-staging listing (rc=$?)"; exit 1; }
S9556_ALL='proof-staging=guest-credential,throwaway-repo,go-file,vm'
[ "$(lastf "$(prow LOCAL 10401)")" = "$S9556_ALL" ] && pass "S1: a proof row needing staging ends in proof-staging=<needs>" || fail "S1: last field of '$(prow LOCAL 10401)'"
has "S1: --why names the go-file need" "$rp" '# staging HIMMEL-10401 go-file (chief): "GO file"'
[ "$(lastf "$(prow LOCAL 10402)")" = 'proof-staging=guest-credential,gh-token,bypass-launch,throwaway-repo,go-file,vm' ] && pass "S2: a Staging: line adds its needs in table order" || fail "S2: last field of '$(prow LOCAL 10402)'"
[ "$(lastf "$(prow RESUME 10403)")" = "$S9556_ALL" ] && pass "S10: a RESUME row with a no-write remainder carries the field" || fail "S10: last field of '$(prow RESUME 10403)'"
[ "$(lastf "$(prow RESUME 10404)")" = "proof-staging=$(cat "$HERE/fixtures/proof-staging-expected.txt")" ] && pass "S4: Staging: none drops the DoD needs and keeps a chief-owed need (shared expected list)" || fail "S4: last field of '$(prow RESUME 10404)'"
[ "$(lastf "$(prow LOCAL 10405)")" = proof ] && pass "S8: Go code style and pat the cache are no need" || fail "S8: last field of '$(prow LOCAL 10405)'"
lacks "S8: and no staging line is printed" "$rp" "# staging HIMMEL-10405"
has "S9: a code remainder beside a chief-owed text keeps its file" "$(prow RESUME 10406)" "files=scripts/lib/p10203-a.sh"
lacks "S9: and carries neither proof nor proof-staging" "$(prow RESUME 10406)" "proof"
for n in 1 2 3 4 5 6 7 8; do
    want="$(printf 'gh-token\ngh-token\nread-secrets\nread-secrets\nbypass-launch\ngo-code\noperator-step\nguest-credential\n' | sed -n "${n}p")"
    [ "$(lastf "$(prow LOCAL "1042$n")")" = "proof-staging=$want" ] && pass "S13 ($n): the $want pattern matches its text" || fail "S13 ($n): last field of '$(prow LOCAL "1042$n")', want $want"
done
for n in 1 2; do
    [ "$(lastf "$(prow LOCAL "1043$n")")" = proof ] && pass "S14 ($n): a case control yields no need" || fail "S14 ($n): last field of '$(prow LOCAL "1043$n")'"
done
[ "$(lastf "$(prow LOCAL 10408)")" = "proof-staging=operator-step" ] && pass "S15: free-text Staging tokens list as one operator-step need" || fail "S15: last field of '$(prow LOCAL 10408)'"
[ "$(lastf "$(prow LOCAL 10440)")" = "proof-staging=vm" ] && pass "11532-proof-staging-vm: a proof naming a fresh test VM ends in proof-staging=vm" || fail "11532-proof-staging-vm: last field of '$(prow LOCAL 10440)'"
[ "$(lastf "$(prow LOCAL 10441)")" = proof ] && pass "11532-proof-staging-vm: no VM is no need" || fail "11532-proof-staging-vm: last field of '$(prow LOCAL 10441)'"
has "S15: and --why keeps every token" "$rp" '# staging HIMMEL-10408 operator-step (operator): "sudoedit the config; rotate the key"'
has "S15: a free-text token beside a matched operator-step keeps both" "$rp" '# staging HIMMEL-10409 operator-step (operator): "operator approves; rotate the key"'
cat > "$WORK/s6-staging.py" <<'EOF'
def needs(mirror_text, answers=(), unread=(), cli=None):
    return [('x-need', 'operator', 'w')]
EOF
ND_STAGING="$WORK/s6-staging.py" require_ok rp runst || exit 1
rp=$RESULT_OUT
[ "$(lastf "$(prow LOCAL 10407)")" = "proof-staging=x-need" ] && pass "S6: the listing takes its needs from the ND_STAGING module" || fail "S6: last field of '$(prow LOCAL 10407)'"
ND_TICKET_POLICY_CLI="$WORK/no-such-cli.mjs" require_ok rp runst || exit 1
rp=$RESULT_OUT
[ "$(lastf "$(prow LOCAL 10407)")" = "proof-staging=unknown" ] && pass "S11: a failed --sections call lists proof-staging=unknown" || fail "S11: last field of '$(prow LOCAL 10407)'"
s11_err="$(ND_STAGING="$WORK/no-such-staging.py" runst 2>&1 >/dev/null)"; s11_rc=$?
[ "$s11_rc" = 3 ] && pass "S11: a proof_staging.py that cannot be loaded exits 3" || fail "S11: a proof_staging.py that cannot be loaded exits 3 (rc $s11_rc)"
has "S11: and says so on stderr" "$s11_err" "# next-dispatchable: proof_staging.py unreadable ("
cat > "$WORK/s12-staging.py" <<'EOF'
import importlib.util, os
_s = importlib.util.spec_from_file_location('proof_staging_real', os.environ['STAGING_REAL'])
_m = importlib.util.module_from_spec(_s)
_s.loader.exec_module(_m)
def __getattr__(name):
    if name == 'needs':
        if os.path.exists(os.environ['STAGING_DEL']):
            os.remove(os.environ['STAGING_DEL'])
        return _m.needs
    raise AttributeError(name)
EOF
MS12="$WORK/m10203b/HIMMEL"; mkdir -p "$MS12"; cp "$MSG/HIMMEL-10407.md" "$MS12/"; cp "$fixture_mirror.versions.tsv" "$WORK/m10203b/HIMMEL.versions.tsv"
GONE_FILE="$MS12/HIMMEL-10407.md"
STAGING_DEL="$GONE_FILE" STAGING_REAL="$HERE/proof_staging.py" ND_STAGING="$WORK/s12-staging.py" NEXT_DISPATCH_MIRROR="$MS12" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-p" require_ok rp bash "$SUT" --classify --top 40 --workers-dir "$WORK/s10203/workers" --workers-from "$WORK/fleet5.json" || exit 1
rp=$RESULT_OUT
[ "$(lastf "$(prow LOCAL 10407)")" = "proof-staging=unknown" ] && pass "S12: a mirror file that vanishes before the listing's second read lists proof-staging=unknown" || fail "S12: last field of '$(prow LOCAL 10407)'"
mkps HIMMEL-10407 "To Do" "Writes: none (chief-run proof, no code)" "- the row is green" "A RED row that fails before the change."
printf '%s\n' "$P_PRS" > "$PRS_TSV"; printf '%s\n' "$P_MERGED" > "$MERGED_TSV"

B91="$WORK/h91/fixture-owner/fixture-repo"; mkdir -p "$B91" "$WORK/h91/.locks/queue/held.lock" "$WORK/h91/.locks/queue/stale.lock" "$WORK/h91/.locks/queue/named.lock"
M91S="$WORK/m91s/HIMMEL"; mkdir -p "$M91S" "$WORK/s91s/workers"; cp "$fixture_mirror.versions.tsv" "$WORK/m91s/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$M91S"
for n in 1 2 3 4 5; do mk "HIMMEL-963$n" "In Progress" Medium '[]' '["v1.0.1"]' '[]' "sibling case $n" "Edit scripts/lib/nd91-s$n.sh."; done
M="$M_SAVE"
for n in 1 2 3 4; do printf '# worker\n> **Writes:** scripts/lib/nd91-s%s.sh\n' "$n" > "$B91/HIMMEL-963$n-N96$n-case-2026-11-06.md"; done
printf '# HIMMEL-9635 worker\n> **Writes:** scripts/lib/nd91-s5.sh\n' > "$B91/N965-ops-2026-11-06.md"
ago "$B91/N965-ops-2026-11-06.md" 3
printf '{"handover":"%s","heartbeat":"%s"}\n' "$B91/N965-ops-2026-11-06.md" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/h91/.locks/queue/named.lock/owner.json"
ago "$B91/HIMMEL-9631-N961-case-2026-11-06.md" 3
ago "$B91/HIMMEL-9632-N962-case-2026-11-06.md" 3
ago "$B91/HIMMEL-9633-N963-case-2026-11-06.md" 3
printf '{"handover":"%s","heartbeat":"%s"}\n' "$B91/HIMMEL-9632-N962-case-2026-11-06.md" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$WORK/h91/.locks/queue/held.lock/owner.json"
printf '{"handover":"%s","heartbeat":"2026-01-01T00:00:00Z"}\n' "$B91/HIMMEL-9633-N963-case-2026-11-06.md" > "$WORK/h91/.locks/queue/stale.lock/owner.json"
mkfleet "$B91/HIMMEL-nextleg-2026-11-06TA-roadmap-chief.fleet.json" "N965:$B91/N965-ops-2026-11-06.md" "N961:$B91/HIMMEL-9631-N961-case-2026-11-06.md" "N962:$B91/HIMMEL-9632-N962-case-2026-11-06.md" "N963:$B91/HIMMEL-9633-N963-case-2026-11-06.md" "N964:$B91/HIMMEL-9634-N964-case-2026-11-06.md"
mkfleet "$B91/HIMMEL-nextleg-2026-11-07TB-roadmap-chief.fleet.json"
NEXT_DISPATCH_MIRROR="$M91S" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify" require_ok s91 bash "$SUT" --classify --top 20 --dispositions --workers-dir "$WORK/s91s/workers" --workers-from "$B91/HIMMEL-nextleg-2026-11-07TB-roadmap-chief.fleet.json" || exit 1
s91=$RESULT_OUT
lacks "an old sibling with no affirmative terminal evidence stays protected" "$s91" "RESUME	HIMMEL-9631	"
has "the unknown sibling remains a visible owner" "$s91" "live worker N961"
lacks "a sibling worker with a fresh queue lock keeps its ticket" "$s91" "RESUME	HIMMEL-9632	"
has "and is named as the owner" "$s91" "# disposition HIMMEL-9632 in-flight owned by live worker N962 of the chief on HIMMEL-nextleg-2026-11-06TA-roadmap-chief"
lacks "a stale heartbeat cannot retire a sibling worker" "$s91" "RESUME	HIMMEL-9633	"
lacks "a fresh lock on a doc whose name carries no ticket keeps the ticket its title names" "$s91" "RESUME	HIMMEL-9635	"
lacks "a sibling doc armed within the hour, its lock not yet taken, keeps its ticket" "$s91" "RESUME	HIMMEL-9634	"

G9="$WORK/g9438"; mkdir -p "$G9"
{ git -C "$G9" init -q -b main && [ "$(git -C "$G9" rev-parse --show-toplevel)" = "$(cd "$G9" && pwd -P)" ]; } \
    || { fail "9438: the fixture main repo could not be created"; printf '\n%d failure(s)\n' "$fails"; exit 1; }
git -C "$G9" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "fix(x): [HIMMEL-9601] merged on main (#4300)" || fail "9438: fixture main"
M9="$WORK/m9438/HIMMEL"; mkdir -p "$M9"
git -C "$G9" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "fix(x): an unrelated slice (#4301)" -m "Follows up [HIMMEL-9603], which is not merged by this commit." || fail "9438: fixture body mention"
M_SAVE="$M"; M="$M9"
mk HIMMEL-9603 "IN CI" Medium '[]' '[]' '[]' "in ci, named only in another commit's body" "Edit scripts/lib/g5.sh."
mk HIMMEL-9601 "IN CI" Medium '[]' '[]' '[]' "in ci, merged on local main" "Edit scripts/lib/g1.sh."
mk HIMMEL-9602 "IN CI" Medium '[]' '[]' '[]' "in ci, not on local main" "Edit scripts/lib/g2.sh."
M="$M_SAVE"
printf '4300\tfix(x): [HIMMEL-9601] merged\tfix/himmel-9601-m\n' > "$WORK/merged9.tsv"
: > "$PRS_TSV"
searches() { SEARCHED="$(grep -c -e "--search $1 " "$GH_ARGS")"; }
run9() {
    NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_GIT_DIR="$1" NEXT_DISPATCH_MAIN_REF="$2" MERGED_TSV="$3" bash "$SUT" --resume-only --workers-from "$WORK/fleet6.json" 2>/dev/null
}
: > "$GH_ARGS"
loc9="$(run9 "$G9" main "$WORK/merged9.tsv")"
has "9438: an IN CI ticket cited on local main is a MERGED-NOT-CLOSED row" "$loc9" "MERGED-NOT-CLOSED	HIMMEL-9601"
searches HIMMEL-9601; n_s9601="$SEARCHED"
[ "$n_s9601" = 0 ] && pass "9438: the ticket cited on local main costs no merged-PR search" || fail "9438: the ticket cited on local main costs no merged-PR search (got $n_s9601)"
has "9438: an IN CI ticket NOT on local main is still asked of GitHub (the ref may lag) and is a RESUME row" "$loc9" "RESUME	HIMMEL-9602"
searches HIMMEL-9602; n_s9602="$SEARCHED"
[ "$n_s9602" = 1 ] && pass "9438: the ticket not on local main is searched once" || fail "9438: the ticket not on local main is searched once (got $n_s9602)"
has "9438: a ticket named only in another commit's body is not called merged by it" "$loc9" "RESUME	HIMMEL-9603"
gh9="$(run9 "$WORK/no-such-git" main "$WORK/merged9.tsv")"
printf '%s\n' "$loc9" > "$WORK/loc9.out"; printf '%s\n' "$gh9" > "$WORK/gh9.out"
cmp -s "$WORK/loc9.out" "$WORK/gh9.out" && pass "9438: output with local git is byte-identical to the GitHub-only output" || fail "9438: output with local git is byte-identical to the GitHub-only output"
printf '4300\tfix(x): [HIMMEL-9602] altered\tfix/himmel-9602-m\n' > "$WORK/merged9-alt.tsv"
alt9="$(run9 "$WORK/no-such-git" main "$WORK/merged9-alt.tsv")" || exit 1
printf '%s\n' "$alt9" > "$WORK/alt9.out" || exit 1
cmp_rc=0
cmp -s "$WORK/loc9.out" "$WORK/alt9.out" || cmp_rc=$?
case "$cmp_rc" in
    1) pass "9438: RED control: one altered line makes the compare fail" ;;
    0) fail "9438: RED control: one altered line must make the compare fail" ;;
    *) fail "9438: RED control: cmp could not compare the two files (rc=$cmp_rc)" ;;
esac
: > "$MERGED_FAIL"
unk9="$(run9 "$G9" no-such-ref "$WORK/merged9.tsv")"
rm -f "$MERGED_FAIL"
has "9438: no local ref and a failed GitHub read is reported as unknown" "$unk9" "merged PRs unknown"
lacks "9438: an unknown merge is not called merged" "$unk9" "MERGED-NOT-CLOSED"
lacks "9438: an unknown merge is not dispatched on a guess" "$unk9" "RESUME	HIMMEL-960"

PM9="$WORK/pm9438"; mkdir -p "$PM9/workers"
export PR_BODY_DIR="$WORK/prbody"; mkdir -p "$PR_BODY_DIR"
printf 'Slice.\n\nRemaining: the second half in scripts/lib/g3.sh\n' > "$PR_BODY_DIR/9611"
printf 'Slice, no tail.\n' > "$PR_BODY_DIR/9612"
M9B="$WORK/m9438b/HIMMEL"; mkdir -p "$M9B"
M_SAVE="$M"; M="$M9B"
mk HIMMEL-9611 "In Progress" Medium '[]' '[]' '[]' "partial with a remainder" "Edit scripts/lib/g3.sh."
mk HIMMEL-9612 "In Progress" Medium '[]' '[]' '[]' "partial with no remainder" "Edit scripts/lib/g4.sh."
M="$M_SAVE"
printf '{"ts":"t","event":"merge","key":"HIMMEL-9611","pr":"9611","contract":"no","result":"noop"}\n{"ts":"t","event":"merge","key":"HIMMEL-9612","pr":"9612","contract":"no","result":"noop"}\n' > "$PM9/status-events.jsonl"
: > "$PRS_TSV"
run9b() {
    local c="$1"; shift
    env "$@" NEXT_DISPATCH_BODY_CACHE="$c" NEXT_DISPATCH_MIRROR="$M9B" NEXT_DISPATCH_GH_CMD="$WORK/gh" bash "$SUT" --resume-only --workers-dir "$PM9/workers" --workers-from "$WORK/fleet5.json" 2>/dev/null
}
check_views() {
    require_ok "cache read log" grep_matches -cF "pr view $2 " "$GH_ARGS" || exit 1
    check "$1" "$3" "$RESULT_OUT"
}
CACHE9="$WORK/body-cache9438.json"; rm -f "$CACHE9"; : > "$GH_ARGS"
b1="$(run9b "$CACHE9" X=1)" || exit 1
b2="$(run9b "$CACHE9" X=1)" || exit 1
has "9438: a partial merge with a remainder is a RESUME row" "$b1" "RESUME	HIMMEL-9611"
printf '%s\n' "$b1" > "$WORK/b1.out"; printf '%s\n' "$b2" > "$WORK/b2.out"
cmp -s "$WORK/b1.out" "$WORK/b2.out" && pass "9438: the second run's output is byte-identical to the first" || fail "9438: the second run's output is byte-identical to the first"
check_views "9438: a merged PR body with a remainder is read once over two runs" 9611 1
check_views "9438: a body with no remainder is never cached (read on both runs)" 9612 2
run9b "$CACHE9" NEXT_DISPATCH_BODY_TTL=0 > /dev/null || exit 1
check_views "9438: a cached body older than the TTL is read again" 9611 2
: > "$GH_ARGS"; rm -f "$CACHE9"
run9b off X=1 > /dev/null || exit 1
run9b off X=1 > /dev/null || exit 1
check_views "9438: with the cache off each run reads the body" 9611 2
rm -f "$CACHE9"; : > "$GH_ARGS"; mv "$PR_BODY_DIR/9611" "$PR_BODY_DIR/9611.away"
bf="$(run9b "$CACHE9" X=1)"
mv "$PR_BODY_DIR/9611.away" "$PR_BODY_DIR/9611"
has "9438: a body gh cannot read is flagged unreadable" "$bf" "NEEDS-CHIEF-NOTE HIMMEL-9611: merged PR #9611 body could not be read (gh failed)"
: > "$GH_ARGS"
bg="$(run9b "$CACHE9" X=1)"
has "9438: an unreadable body was not cached: the next run reads it" "$bg" "RESUME	HIMMEL-9611"
printf 'garbage{' > "$CACHE9"
bh="$(run9b "$CACHE9" X=1)"
has "9438: a corrupt cache file is ignored, the body is read again" "$bh" "RESUME	HIMMEL-9611"

cat > "$WORK/gh-rl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_ARGS"
echo 'GraphQL: API rate limit already exceeded for user ID 1. (RATE_LIMIT)' >&2
exit 1
EOF
chmod +x "$WORK/gh-rl"
RL_BOUND=30
: > "$GH_ARGS"
rl_t0="$(date +%s)"
rl9="$(NEXT_DISPATCH_MIRROR="$M9" NEXT_DISPATCH_GH_CMD="$WORK/gh-rl" NEXT_DISPATCH_GIT_DIR="$G9" NEXT_DISPATCH_MAIN_REF=main timeout -k 2 "$RL_BOUND" bash "$SUT" --resume-only --workers-from "$WORK/fleet6.json")"; rl_rc=$?
rl_secs=$(( $(date +%s) - rl_t0 ))
[ "$rl_rc" = 0 ] && pass "9438: a rate-limited gh does not hang the dispatcher (rc $rl_rc)" || fail "9438: a rate-limited gh does not hang the dispatcher (rc $rl_rc after ${rl_secs}s, bound ${RL_BOUND}s)"
[ "$rl_secs" -lt "$RL_BOUND" ] && pass "9438: a rate-limited gh returns within ${RL_BOUND}s (took ${rl_secs}s)" || fail "9438: a rate-limited gh returns within ${RL_BOUND}s (took ${rl_secs}s)"
has "9438: the output names the rate limit" "$rl9" "# quota-pause QUOTA-PAUSE"
lacks "9438: a rate-limited read lists no IN CI row" "$rl9" "RESUME	HIMMEL-960"

S1D="$WORK/s1d"; mkdir -p "$S1D"; export DD_DIR="$S1D"
: > "$S1D/prs.tsv"
S1M="$WORK/s1m/HIMMEL"; mkdir -p "$S1M"
M_SAVE="$M"; M="$S1M"
mk HIMMEL-9701 "In Progress" High '[]' '["v1.0.1"]' '[]' "in work, its file is a live worker's" "Edit scripts/s1/own.sh only."
mk HIMMEL-9702 "To Do" High '[]' '["v1.0.1"]' '[]' "first on a shared file" "Edit scripts/s1/shared.sh only."
mk HIMMEL-9703 "To Do" Medium '[]' '["v1.0.1"]' '[]' "second on a shared file" "Edit scripts/s1/shared.sh too."
mk HIMMEL-9704 "To Do" Medium '[]' '["v1.0.1"]' '[]' "free" "Edit scripts/s1/free.sh only."
M="$M_SAVE"
cp "$fixture_mirror.versions.tsv" "$WORK/s1m/HIMMEL.versions.tsv"
S1W="$WORK/HIMMEL-9700-N97-s1.md"
printf '# live\n> **Writes:** scripts/s1/own.sh\n' > "$S1W"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N97"}]}\n' "$S1W" > "$WORK/fleet-s1.json"
s1run() { NEXT_DISPATCH_MIRROR="$S1M" NEXT_DISPATCH_GH_CMD="$WORK/gh-dd" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --top 20 --workers-from "$WORK/fleet-s1.json" "$@" 2>/dev/null; }
s1_out="$(s1run)"
s1_ro="$(s1run --resume-only)"
has "S1: an In Progress ticket on a live worker's Writes file is a RESUME row" "$s1_out" "RESUME	HIMMEL-9701"
lacks "S1: no RESUME-HELD line is printed (full pass)" "$s1_out" "RESUME-HELD"
has "S1: --resume-only lists it too" "$s1_ro" "RESUME	HIMMEL-9701"
lacks "S1: no RESUME-HELD line is printed (--resume-only)" "$s1_ro" "RESUME-HELD"
has "S1: the RESUME row prints the live worker overlap" "$s1_out" "# overlap HIMMEL-9701 scripts/s1/own.sh with live worker N97"
has "S1: two To Do tickets on one file are both listed (first)" "$s1_out" "HIMMEL-9702	"
has "S1: two To Do tickets on one file are both listed (second)" "$s1_out" "HIMMEL-9703	"
has "S1: the later one carries the listed overlap" "$s1_out" "# overlap HIMMEL-9703 scripts/s1/shared.sh with listed HIMMEL-9702"
lacks "S1: no collision drop is counted" "$(s1run --why)" "# drop HIMMEL-9703 collision"
S1U="$WORK/s1u"; mkdir -p "$S1U"
printf '5001\tfix(x): one\tfix/one\n5002\tfix(x): huge\tfix/huge\n' > "$S1U/prs.tsv"
printf 'scripts/s1/pr-one.sh\n' > "$S1U/files-5001"
: > "$S1U/fail-5002"
s1u_out="$(DD_DIR="$S1U" s1run)"
has "S1: an unreadable PR files read still lists the To Do rows" "$s1u_out" "HIMMEL-9704	"
has "S1: an unreadable PR files read still lists the RESUME row" "$s1u_out" "RESUME	HIMMEL-9701"
has "S1: an unreadable PR files read prints overlap unknown for that PR" "$s1u_out" "# overlap unknown for PR 5002"
lacks "S1: an unreadable PR files read does not mark every open PR unknown" "$s1u_out" "open PRs unknown"
cat > "$WORK/holds-log.py" <<'EOF'
import os, runpy, sys
with open(os.environ['HOLDS_LOG'], 'a') as f:
    f.write(sys.argv[1] + '\n')
sys.argv = [os.environ['STUB_REAL_HOLDS']] + sys.argv[1:]
runpy.run_path(os.environ['STUB_REAL_HOLDS'], run_name='__main__')
EOF
S1P="$WORK/s1p"; mkdir -p "$S1P"
printf '5301\tfix(x): three\tfix/three\n' > "$S1P/prs.tsv"
printf 'scripts/s1/pr-three.sh\n' > "$S1P/files-5301"
export HOLDS_LOG="$WORK/holds-log.txt"; : > "$HOLDS_LOG"
DD_DIR="$S1P" STUB_REAL_HOLDS="$HOLDS_PY" ND_HOLDS="$WORK/holds-log.py" s1run --why > /dev/null
has "S1: control: the holds.py shim ran (parse of the live worker's doc)" "$(cat "$HOLDS_LOG")" "parse"
lacks "S1: the dispatcher calls no holds.py sync-prs" "$(cat "$HOLDS_LOG")" "sync-prs"
lacks "S1: the dispatcher calls no holds.py gc" "$(cat "$HOLDS_LOG")" "gc"
lacks "S1: the dispatcher calls no holds.py read" "$(cat "$HOLDS_LOG")" "read"
printf '# live\nno scope named here\n' > "$WORK/HIMMEL-795-N10-noscope.md"
mkfleet "$WORK/fleet-s10.json" "N5:$WORK/HIMMEL-790-N5-series.md" "N10:$WORK/HIMMEL-795-N10-noscope.md"
sk="$(runs "$SM" 1 --workers-from "$WORK/fleet-s10.json" --why)"
has "S1: a scope-less live worker no longer removes the STACKABLE note" "$sk" "STACKABLE HIMMEL-851 $WORK/HIMMEL-790-N5-series.md"
has "S1: and the scope-less worker is named overlap unknown" "$sk" "# overlap unknown for live worker N10"
has "S1: the header still says live workers unknown (tick reads it)" "$sk" "live workers unknown"
newmir s1fam
mk HIMMEL-870 "To Do" High '[]' '["v1.0.1"]' '[]' "a sub-task in docs/handover" "Edit docs/handover/fa-85.md."
mk HIMMEL-871 "To Do" High '[]' '["v1.0.1"]' '[]' "another sub-task in docs/handover" "Edit docs/handover/sub/fb-85.md."
for k in 870 871; do retype "$M/HIMMEL-$k.md" "Sub-task"; reparent "$M/HIMMEL-$k.md" HIMMEL-860; done
S1FAM="$M"
sf1="$(runs "$S1FAM" 1 --workers-from "$WORK/fleet-s10.json" --why)"
has "S1: a scope-less live worker no longer removes the SERIES FAMILY row" "$sf1" "SERIES FAMILY docs/handover HIMMEL-870,HIMMEL-871"
has "S1: the family run names the scope-less worker overlap unknown" "$sf1" "# overlap unknown for live worker N10"
mkfleet "$WORK/fleet-s11.json" "N11:$WORK/HIMMEL-851-N11-gone.md"
sf2="$(runs "$S1FAM" 1 --workers-from "$WORK/fleet-s11.json" --why)"
lacks "9335 flip2824: an unreadable worker doc withholds the SERIES FAMILY row (N1 sets owners_unknown)" "$sf2" "SERIES FAMILY docs/handover HIMMEL-870,HIMMEL-871"
has "S1: an unreadable worker doc prints overlap unknown for that worker" "$sf2" "# overlap unknown for live worker N11"
sf3="$(runs "$SM" 1 --workers-from "$WORK/fleet-s11.json" --why)"
has "S1: control: an unreadable worker doc still owns the key in its name" "$sf3" "# drop HIMMEL-851 owned by live worker N11"
sf4="$(runs "$S1FAM" 1 --workers-from "$WORK/no-such-fleet.json" --why)"
lacks "S1: control: a missing manifest (owners unknown) still withholds SERIES FAMILY" "$sf4" "SERIES FAMILY docs/handover"
S1Q="$WORK/s1q"; mkdir -p "$S1Q"
S1NOW=1794000000
q8_at() { python3 -I -c 'import datetime, sys
print(datetime.datetime.fromtimestamp(float(sys.argv[1]) - float(sys.argv[2]) * 86400, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$S1NOW" "$1"; }
S1QM="$WORK/s1qm/HIMMEL"; mkdir -p "$S1QM"
M_SAVE="$M"; M="$S1QM"
mk HIMMEL-9710 "To Do" High '[]' '["v1.0.1"]' '[]' "named by a PR from outside" "Edit scripts/s1/q8.sh only."
M="$M_SAVE"
cp "$fixture_mirror.versions.tsv" "$WORK/s1qm/HIMMEL.versions.tsv"
printf 'scripts/s1/q8-other.sh\n' > "$S1Q/files-5201"
q8run() {
    local cross="$1" days="$2"
    printf '5201\tfix(x): [HIMMEL-9710] a change from outside\tfork/q8\t%s\t%s\n' "$cross" "$(q8_at "$days")" > "$S1Q/prs.tsv"
    NEXT_DISPATCH_NOW="$S1NOW" DD_DIR="$S1Q" NEXT_DISPATCH_MIRROR="$S1QM" NEXT_DISPATCH_GH_CMD="$WORK/gh-dd" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --top 20 --why 2>/dev/null
}
q8_8="$(q8run true 8)"
lacks "Q8: an outside PR idle 8 days still owns the key it names: it is not listed" "$q8_8" "LOCAL	HIMMEL-9710"
has "Q8: and the drop line names the PR and its idle days" "$q8_8" "# drop HIMMEL-9710 owned by open PR 5201 (idle 8d)"
q8_7="$(q8run true 7)"
has "Q8: 7 days idle owns as well" "$q8_7" "# drop HIMMEL-9710 owned by open PR 5201 (idle 7d)"
q8_3="$(q8run true 3)"
has "Q8: control: an outside PR idle 3 days still owns the key" "$q8_3" "# drop HIMMEL-9710 owned by open PR 5201"
lacks "Q8: control: and the key is not listed" "$q8_3" "LOCAL	HIMMEL-9710"
q8_in="$(q8run false 30)"
has "Q8: control: an inside PR idle 30 days still owns the key" "$q8_in" "# drop HIMMEL-9710 owned by open PR 5201"
q8_30="$(q8run true 30)"
has "10378 X2: an outside PR idle 30 days owns, idle printed" "$q8_30" "# drop HIMMEL-9710 owned by open PR 5201 (idle 30d)"
lacks "10378 X2: and no outside-PR overlap line is printed" "$q8_30" "also named by outside PR"
printf '5201\tfix(x): [HIMMEL-9710] a change from outside\tfork/q8\ttrue\tnot-a-date\n' > "$S1Q/prs.tsv"
NEXT_DISPATCH_NOW="$S1NOW" DD_DIR="$S1Q" NEXT_DISPATCH_MIRROR="$S1QM" NEXT_DISPATCH_GH_CMD="$WORK/gh-dd" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" require_ok q8_bad bash "$SUT" --classify --top 20 --why || exit 1
q8_bad=$RESULT_OUT
has "10378 X3: an outside PR whose updatedAt does not parse owns, idle unknown" "$q8_bad" "# drop HIMMEL-9710 owned by open PR 5201 (idle unknown)"
printf '5201\tfix(x): [HIMMEL-9710] a change from outside\tfork/q8\ttrue\t%s\n' "$(q8_at 8)" > "$S1Q/prs.tsv"
NEXT_DISPATCH_NOW="$S1NOW" DD_DIR="$S1Q" NEXT_DISPATCH_MIRROR="$S1QM" NEXT_DISPATCH_GH_CMD="$WORK/gh-dd" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" require_ok q8_dis bash "$SUT" --classify --top 20 --dispositions || exit 1
q8_dis=$RESULT_OUT
has "10378 X4: the disposition line carries the idle days" "$q8_dis" "# disposition HIMMEL-9710 owned by open PR 5201 (idle 8d)"

CL="$WORK/cl"; mkdir -p "$CL/state/workers"; : > "$CL/doc.md"
printf '{"schema":1,"workers":[]}\n' > "$CL/own.fleet.json"
CLM="$WORK/clm/HIMMEL"; mkdir -p "$CLM"; cp "$S1QM"/*.md "$CLM/"; cp "$WORK/s1qm/HIMMEL.versions.tsv" "$WORK/clm/HIMMEL.versions.tsv"
M_SAVE="$M"; M="$CLM"
mk HIMMEL-9712 "To Do" High '[]' '[]' '[]' "versionless, cloud-held" "Edit scripts/s1/q9.sh only."
mk HIMMEL-9713 "Done" High '[]' '["v1.0.1"]' '[]' "done, cloud row" "Edit scripts/s1/q10.sh only."
M="$M_SAVE"
CL_NOW="$(date +%s)"
cat > "$WORK/gh-cl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CL_DIR/gh.args"
if [ "$2" = list ]; then
    case "$*" in
        *'--state all'*)
            [ -f "$CL_DIR/stall" ] && sleep 5
            [ -f "$CL_DIR/fail" ] && exit 1
            cat "$CL_DIR/search.json" ;;
        *) : ;;
    esac
fi
EOF
chmod +x "$WORK/gh-cl"
cl_at() { python3 -I -c 'import datetime, sys
print(datetime.datetime.fromtimestamp(float(sys.argv[1]) - float(sys.argv[2]) * 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$CL_NOW" "$1"; }
cl_row() { printf '%s\t%s\t%s\tclaude --teleport %s\n' "$1" "${3:-HIMMEL-9710}" "$2" "$2"; }
cl_pr() {
    CL_NOW="$CL_NOW" python3 -I -c 'import json, os, sys, datetime
n, st, h, now = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(os.environ["CL_NOW"])
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
c = iso(now - h * 3600)
com = [{"body": sys.argv[4], "createdAt": iso(now - 600)}] if len(sys.argv) > 4 else []
print(json.dumps([{"number": int(n), "title": "fix(x): [HIMMEL-9710] cloud", "body": "cloud-pilot: HIMMEL-9710", "state": st,
  "headRefName": "claude/himmel-9710-x", "createdAt": c, "mergedAt": c if st == "MERGED" else None,
  "closedAt": c if st != "OPEN" else None, "comments": com}]))' "$@"; }
cl_edit() {
    python3 -I -c 'import json, sys
o = json.load(sys.stdin)[0]
exec(sys.argv[1])
print(json.dumps([o]))' "$1"; }
cl_run() { NEXT_DISPATCH_NOW="$CL_NOW" CL_DIR="$CL" TICKET_STATUS_STATE_DIR="$CL/state" NEXT_DISPATCH_MIRROR="$CLM" NEXT_DISPATCH_GH_CMD="$WORK/gh-cl" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --top 20 --why --doc "$CL/doc.md" --workers-from "$CL/own.fleet.json" --workers-dir "$CL/state/workers" 2>/dev/null; }
cl_run_t() { NEXT_DISPATCH_NOW="$CL_NOW" CL_DIR="$CL" TICKET_STATUS_STATE_DIR="$CL/state" NEXT_DISPATCH_MIRROR="$CLM" NEXT_DISPATCH_GH_CMD="$WORK/gh-cl" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify2" bash "$SUT" --classify --why-ticket "$KP-9710" --doc "$CL/doc.md" --workers-dir "$CL/state/workers" 2>/dev/null; }
cl_reset() { rm -rf "$CL/fail" "$CL/stall" "$CL/state/status-events.jsonl" "$CL/gh.args"; : > "$CL/gh.args"; printf '[]\n' > "$CL/search.json"; }
cl_take() { printf '{"event":"cloud-takeover","key":"%s","session":"%s","owner":"chief","reason":"r","result":"done"}\n' "$1" "$2" >> "$CL/state/status-events.jsonl"; }
cl_reads() { grep -c -e '--state all' "$CL/gh.args"; }

cl_reset; cl_row "$(cl_at 60)" session_p > "$CL/cloud-sessions.tsv"
o="$(cl_run)"
has "10378 C1: a cloud row 60 hours old with no PR still owns, idle printed" "$o" "# drop HIMMEL-9710 owned by cloud session session_p (idle 2d, no end event)"
lacks "10378 C1: and the key is not listed" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"
o="$(cl_run)"
has "10378 C2: a 10 hour old row names its session and no end event" "$o" "owned by cloud session session_p (idle 0d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 MERGED 5 > "$CL/search.json"
o="$(cl_run)"
has "10378 C3: an attributed MERGED PR ends the session: the key is listed" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 CLOSED 5 > "$CL/search.json"
o="$(cl_run)"
has "10378 C4: an attributed CLOSED PR ends the session: the key is listed" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 MERGED 20 > "$CL/search.json"
o="$(cl_run)"
has "10378 C5: a MERGED PR made before the launch does not end the session" "$o" "owned by cloud session session_p (idle 0d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; touch "$CL/fail"
o="$(cl_run)"
has "10378 C6: a failed PR read keeps the key owned, end unknown" "$o" "(idle 0d, end unknown)"
lacks "10378 C6: and the key is not listed" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 MERGED 5 | python3 -I -c 'import json, sys
print(json.dumps(json.load(sys.stdin) * 100))' > "$CL/search.json"
o="$(cl_run)"
has "10378 C7: a full page of 100 PRs is unknown, so owned" "$o" "(idle 0d, end unknown)"

cl_reset; cl_row garbage session_p > "$CL/cloud-sessions.tsv"
o="$(cl_run)"
has "10378 C8: a launch time that does not parse is unknown, so owned" "$o" "owned by cloud session session_p (idle unknown, end unknown)"
lacks "10378 C8: and the key is not listed" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_take himmel-9710 session_p
o="$(cl_run)"
has "10378 C9: a takeover row for the session lists the key (lowercase key read)" "$o" "LOCAL	HIMMEL-9710"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_take himmel-9710 session_q
o="$(cl_run)"
has "10378 C10: a takeover row for another session frees nothing" "$o" "owned by cloud session session_p (idle 0d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; mkdir "$CL/state/status-events.jsonl"
o="$(cl_run)"
has "10378 C11: an unreadable events log keeps the key owned" "$o" "owned by cloud session session_p"
rmdir "$CL/state/status-events.jsonl"

cl_reset; { cl_row "$(cl_at 30)" session_a; cl_row "$(cl_at 10)" session_b; } > "$CL/cloud-sessions.tsv"; cl_take HIMMEL-9710 session_a
o="$(cl_run)"
has "10378 C12: a takeover frees only the session it names; the other still owns" "$o" "owned by cloud session session_b (idle 0d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 OPEN 5 'CLOUD-BLOCKED need a person' > "$CL/search.json"
o="$(cl_run)"
has "10378 C13: a CLOUD-BLOCKED comment on the open PR reads blocked" "$o" "owned by cloud session session_p (idle 0d, blocked)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; touch "$CL/stall"
o="$(NEXT_DISPATCH_GH_TIMEOUT=2 cl_run)"
has "10378 C14: a stalled cloud read keeps the key owned, end unknown" "$o" "(idle 0d, end unknown)"
has "10378 C14: and the run still lists the rest" "$o" "# dropped from"
lacks "10378 C14: and sets no run-wide gh-stall" "$o" "# gh-stall"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 MERGED 5 | cl_edit 'del o["createdAt"]' > "$CL/search.json"
o="$(cl_run)"
has "10378 C15: a PR with no createdAt is unknown, so owned" "$o" "(idle 0d, end unknown)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"
o="$(cl_run_t)"
has "10378 C16: --why-ticket still reports the ticket" "$o" "HIMMEL-9710"
check "10378 C16: --why-ticket makes no cloud read" "0" "$(cl_reads)"

cl_reset; { cl_row "$(cl_at 10)" session_p HIMMEL-9710; cl_row "$(cl_at 10)" session_v HIMMEL-9712; cl_row "$(cl_at 10)" session_d HIMMEL-9713; } > "$CL/cloud-sessions.tsv"
o="$(cl_run)"
check "10378 C17: one read per open candidate key and none for the Done key" "2" "$(cl_reads)"
has "10378 C17: the cloud-held line names every held key in key order" "$o" "# cloud-held 2: HIMMEL-9710 (session_p, idle 0d, no end event), HIMMEL-9712 (session_v, idle 0d, no end event)"

cl_reset; python3 -I -c 'import os, time
os.environ["TZ"] = "Europe/Berlin"; time.tzset()
print(time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(time.time() - 60 * 3600)))' > "$CL/naive-time"
cl_row "$(cat "$CL/naive-time")" session_p > "$CL/cloud-sessions.tsv"
o="$(TZ=Europe/Berlin cl_run)"
has "10378 C18: a naive local launch time reads in the station zone" "$o" "(idle 2d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_pr 6001 MERGED 5 > "$CL/search.json"
o="$(cl_run)"
lacks "10378 C19: control: an ended session prints no cloud-held line" "$o" "# cloud-held"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"
cl_pr 6001 MERGED 5 | cl_edit 'o["body"] = "notes: the brief line cloud-pilot: HIMMEL-9710 is quoted here"; o["headRefName"] = "docs/x"; o["comments"] = []' > "$CL/search.json"
o="$(cl_run)"
lacks "10378 C20: a PR that only quotes the cloud-pilot line mid-line does not end the session" "$o" "LOCAL	HIMMEL-9710"
has "10378 C20: and the session still owns" "$o" "owned by cloud session session_p (idle 0d, no end event)"

cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"; cl_take HIMMEL-9710 session_p
o="$(cl_run_t)"
has "10378 C21: control: --why-ticket still reports the ticket" "$o" "HIMMEL-9710"
lacks "10378 C21: control: --why-ticket prints no cloud owner text" "$o" "owned by cloud session"
lacks "10378 C21: control: and no old cloud owner text" "$o" "owned by a cloud session"
check "10378 C21: control: and makes no read" "0" "$(cl_reads)"

CLM_SAVE="$CLM"; CLM="$WORK/clm22/HIMMEL"; mkdir -p "$CLM"; cp "$CLM_SAVE"/*.md "$CLM/"; printf 'v1.0.1\ttrue\t\n' > "$WORK/clm22/HIMMEL.versions.tsv"
cl_reset; cl_row "$(cl_at 10)" session_p > "$CL/cloud-sessions.tsv"
o="$(cl_run)"
CLM="$CLM_SAVE"
has "10378 C22: the cloud-held line prints when the mirror has no open version" "$o" "# cloud-held 1: HIMMEL-9710 (session_p, idle 0d, no end event)"

exec bash "$HERE/testlib-next-dispatchable-predicates.sh" "$WORK" "$REAL_HOME" "$fails" "$M" "$CGM" "$WORKER" "$sf1"
