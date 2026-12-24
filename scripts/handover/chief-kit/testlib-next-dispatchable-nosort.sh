# shellcheck shell=bash
# shellcheck disable=SC2015,SC2154
# A plain run does no sorting. Sourced by test-next-dispatchable.sh (uses its WORK, SUT, KP, mk, has, lacks, check).
# No NEXT_DISPATCH_CLASSIFY_CMD and no NEXT_DISPATCH_JIRA_CMD here: a `node` shim on PATH answers, and logs, both the
# real classifier (scripts/lanes/cloud-route.mjs) and the real jira CLI, so these rows see what a station run starts.

NS="$WORK/ns"; mkdir -p "$NS/bin"
NS_REAL_NODE="$(command -v node)"
cat > "$NS/bin/node" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    */scripts/lanes/cloud-route.mjs) echo "$*" >> "$NS_SORT_LOG"; exit 0 ;;
    */scripts/jira/dist/index.js)
        [ "${2:-}" = get ] || exit 2
        echo "$3" >> "$NS_JIRA_LOG"
        st="$(awk -v k="$3" '$1 == k {sub(/^[^ ]+ /, ""); print}' "$NS_STATUS")"
        [ "$st" != '!' ] || exit 1
        printf '%s\tTask\t%s\tlive\n' "$3" "${st:-To Do}"
        exit 0 ;;
esac
exec "$NS_REAL_NODE" "$@"
EOF
chmod +x "$NS/bin/node"
export NS_REAL_NODE NS_SORT_LOG="$NS/sort.log" NS_JIRA_LOG="$NS/jira.log" NS_STATUS="$NS/status.txt"

ns_run() {
    local mir="$1" flag="$2"; shift 2
    : > "$NS_SORT_LOG"; : > "$NS_JIRA_LOG"
    PATH="$NS/bin:$PATH" HIMMEL_FLAG_STACKED_SERIES="$flag" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" \
        NEXT_DISPATCH_PR_SNAPSHOT=off bash "$SUT" "$@" 2>/dev/null
}
ns_reads() { LC_ALL=C sort "$NS_JIRA_LOG" | paste -sd, -; }
ns_row() { printf '%s\n' "$1" | grep -E "^(LOCAL|LOCAL\?|CLOUD|SERIES|DESIGN)	([^	]*	)?$2" | head -n 1; }
ns_mirror() { M="$NS/$1/ACME"; mkdir -p "$M"; printf 'v1.0.1\tfalse\t\n' > "$NS/$1/ACME.versions.tsv"; }

NS_M_SAVE="$M"; NS_PRS_SAVE="$(cat "$PRS_TSV")"; : > "$PRS_TSV" # read-sink-ok: the fixture file this suite writes in its own scratch folder

ns_mirror twenty
mk ACME-2001 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook one" "Edit scripts/hooks/ns-hook.sh only."
for n in 2002 2003; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "ns $n" "Edit scripts/lib/ns$n.sh only."; done
mk ACME-2004 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by ACME-2030"]' "blocked live" "Edit scripts/lib/ns2004.sh only."
mk ACME-2005 "To Do" Medium '[]' '["v1.0.1"]' '["blocked by ACME-2006"]' "blocked by a row" "Edit scripts/lib/ns2005.sh only."
n=2006; while [ "$n" -le 2020 ]; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "ns $n" "Edit scripts/lib/ns$n.sh only."; n=$((n + 1)); done
mk ACME-2030 "Done" Medium '[]' '[]' '[]' "blocker" "Edit scripts/lib/ns2030.sh only."
printf 'ACME-2002 Done\nACME-2003 !\nACME-2030 In Progress\n' > "$NS_STATUS"
NS_M="$M"

ns="$(ns_run "$NS_M" 0 --top 8 --why)"
check "11797: a plain run over 20 candidates starts the sorting 0 times" 0 "$(grep -c . "$NS_SORT_LOG")"
check "11797: it reads live only the blockers and the tickets printed or dropped at print, once each" \
    "ACME-2001,ACME-2002,ACME-2003,ACME-2006,ACME-2007,ACME-2008,ACME-2009,ACME-2010,ACME-2011,ACME-2030" "$(ns_reads)"
check "11797: 8 rows are printed" 8 "$(printf '%s\n' "$ns" | grep -cE '^(LOCAL|LOCAL\?|CLOUD)	')"
has "11797: a ticket that is live To Do prints LOCAL" "$ns" "LOCAL	ACME-2006	"
check "11797: a ticket on scripts/hooks/ has hook" hook "$(ns_row "$ns" ACME-2001 | awk -F'\t' '{print $NF}')"
lacks "11797: a ticket off scripts/hooks/ has no hook" "$(ns_row "$ns" ACME-2006)" "	hook"
lacks "11797: a live Done ticket is not listed" "$ns" "LOCAL	ACME-2002	"
has "11797: and it is dropped with its live status" "$ns" "# drop ACME-2002 live status Done"
has "11797: the next candidate gets its slot" "$ns" "LOCAL	ACME-2011	"
lacks "11797: and no more than that" "$ns" "LOCAL	ACME-2012	"
has "11797: an unreadable ticket prints LOCAL?" "$ns" "LOCAL?	ACME-2003	"
has "11797: a blocker that is live open still drops its ticket" "$ns" "# drop ACME-2004 blocker ACME-2030 (reopened live)"

printf 'ACME-2030 Done\n' > "$NS_STATUS"
nsb="$(ns_run "$NS_M" 0 --top 8)"
has "11797: control: with the blocker Done live, its ticket is listed" "$nsb" "LOCAL	ACME-2004	"
has "11797: control: and the ticket read Done above is listed when it is To Do" "$nsb" "LOCAL	ACME-2002	"

printf 'ACME-2002 Done\nACME-2030 In Progress\n' > "$NS_STATUS"
nsn="$(ns_run "$NS_M" 0 --top 8 --no-classify)"
check "11797: control: --no-classify reads nothing live" "" "$(ns_reads)"
has "11797: control: --no-classify prints LOCAL? from the mirror alone" "$nsn" "LOCAL?	ACME-2002	"

ns_run "$NS_M" 0 --top 8 --classify > /dev/null
[ -s "$NS_SORT_LOG" ] && pass "11797: --classify starts the sorting" || fail "11797: --classify started no sorting"

ns_mirror series
mk ACME-2101 "To Do" Medium '[]' '["v1.0.1"]' '[]' "head" "Edit scripts/lib/ns-x.sh only."
mk ACME-2102 "To Do" Medium '[]' '["v1.0.1"]' '[]' "done joiner" "Edit scripts/lib/ns-x.sh only."
mk ACME-2103 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook joiner" "Edit scripts/lib/ns-x.sh and scripts/hooks/ns-join.sh."
mk ACME-2104 "To Do" Medium '[]' '["v1.0.1"]' '[]' "no join" "Edit scripts/lib/ns-y.sh only."
printf 'ACME-2102 Done\n' > "$NS_STATUS"
nss="$(ns_run "$M" 1 --top 1 --why)"
has "11797: a ticket that joins a series sets its hook; a live Done one does not join" "$nss" \
    "SERIES	LOCAL	ACME-2101,ACME-2103	Medium	v1.0.1	files=scripts/lib/ns-x.sh,scripts/hooks/ns-join.sh	hook"
has "11797: the live Done joiner is dropped with its live status" "$nss" "# drop ACME-2102 live status Done"
check "11797: a ticket that cannot join a full list is not read" "ACME-2101,ACME-2102,ACME-2103" "$(ns_reads)"

ns_mirror hookhead
mk ACME-2111 "To Do" Medium '[]' '["v1.0.1"]' '[]' "hook head" "Edit scripts/hooks/ns-head.sh only."
mk ACME-2112 "To Do" Medium '[]' '["v1.0.1"]' '[]' "joiner" "Edit scripts/hooks/ns-head.sh only."
: > "$NS_STATUS"
nsh="$(ns_run "$M" 1 --top 1)"
has "11797: a series whose head writes a hook has hook" "$nsh" "SERIES	LOCAL	ACME-2111,ACME-2112	Medium	v1.0.1	files=scripts/hooks/ns-head.sh	hook"

ns_mirror design
cat > "$NS/core.js" <<'EOF'
const a = process.argv.slice(2);
if (a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('CORE ' + k + ' label core');
else { for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('NO-SPEC ' + k); process.exit(1); }
EOF
for n in 2201 2202; do mk "ACME-$n" "To Do" Medium '[]' '["v1.0.1"]' '[]' "core $n" "Edit scripts/lib/ns$n.sh only."; done
printf 'ACME-2201 Done\n' > "$NS_STATUS"
nsd="$(NEXT_DISPATCH_JIRA_CLI="$NS/core.js" ns_run "$M" 0 --top 1)"
has "11797: a live Done core ticket gives its slot to the next DESIGN row" "$nsd" "DESIGN	ACME-2202	"
lacks "11797: and prints no DESIGN row itself" "$nsd" "DESIGN	ACME-2201	"

M="$NS_M_SAVE"; printf '%s\n' "$NS_PRS_SAVE" > "$PRS_TSV"
