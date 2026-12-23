#!/usr/bin/env bash
# evidence: With 24 pool rows parked by a pool-disposition line and one waiting, the chief waiter's wake says dispatchable=1, a fully parked pool still wakes with dispatchable=0, and a pool with no such line counts every row.
# verify: fix
# mutate: scripts/handover/chief-kit/chief-wait.sh::grep -vxF -f <(printf
# not-shown: the real tick, the real next-dispatchable pool read and a live fleet; the tick, the dispatcher and the bank verdict are stubs, and the tick line's dispatchable= field is covered by the parked tick suite (https://github.com/yotamleo-org/Himmel/blob/main/scripts/handover/chief-kit/next-dispatchable.sh)
set -u

src="$PWD/scripts/handover/chief-kit"
[ -f "$src/chief-wait.sh" ] || { echo "setup: chief-wait.sh is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-10882.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

stub="$w/stub"
mkdir -p "$stub" "$w/ho" "$w/stub-jira" "$w/acks"
printf 'TICK 03:00 hb=1m workers=N1:FRESH livestate=ok procs=2 models=x ceiling=ok atq=0 suites=0alive/0dead prs=#10 bank=5h8/wk15/codex=? fill=40 tails=N1:LIVE inbox=none tick=UNKNOWN fleet=3/15 capacity=UNDERFILLED:7 gql=4000/04:00 orphans=none nonces=ok legset=ok board=ok denials=none or=skip fails=none\n' > "$stub/tick.line"
printf 'PROCEED\n' > "$stub/bank"
printf '#!/usr/bin/env bash\ncat "%s/tick.line"\n' "$stub" > "$stub/tick.sh"
printf '#!/usr/bin/env bash\ncat "%s/bank"\n' "$stub" > "$stub/bank.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/off.sh"
printf '#!/usr/bin/env bash\nexit 2\n' > "$stub/budget-off.sh"
cat > "$stub/dispatch.sh" <<'EOF'
#!/usr/bin/env bash
case " $* " in
    *" --priority-pool-only "*)
        for n in $(seq 9401 9425); do printf 'RESUME\tDEMO-%s\tMedium\tv1\trow\tfiles=p%s.sh\n' "$n" "$n"; done
        printf '# pool-owed DEMO-9430 proof\n# pool=25/50\n'
        case " $* " in *" --dispositions "*) for n in $(seq 9401 9425); do printf '# disposition DEMO-%s listed RESUME\n' "$n"; done ;; esac ;;
esac
EOF
cat > "$w/stub-jira/index.js" <<'EOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
chmod +x "$stub"/*.sh

doc="$w/chief.md"
write_doc() {
    printf '# chief\n\n## Live state\n'
    [ "$1" -lt 9401 ] || for n in $(seq 9401 "$1"); do printf 'pool-disposition: DEMO-%s question operator decision 268\n' "$n"; done
    printf '\n## Results\n'
}

arm() {
    local inbox="$1" out="$2" secs="$3"
    env STUB="$stub" HANDOVER_DIR="$w/ho" USER_SLUG=tester HIMMEL_CORE_CHECK_BATCH=off HIMMEL_VMLEASE_PROBE="$w/no-vmlease" \
        HIMMEL_DENIAL_ACK_DIR="$w/acks" HIMMEL_RELEASE_STATE_DIR="$w/no-release" NEXT_DISPATCH_JIRA_CLI="$w/stub-jira/index.js" \
        CHIEF_WAIT_TICK="$stub/tick.sh" CHIEF_WAIT_USAGE="$stub/bank.sh" CHIEF_WAIT_DISPATCH="$stub/dispatch.sh" \
        CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.2 CHIEF_WAIT_FAIL_WAKE=1000 CHIEF_WAIT_UNDERFILL_REPOOL_SEC=1 CHIEF_WAIT_REPOOL_TIMEOUT=5 \
        CHIEF_WAIT_PAGE_CMD="$stub/off.sh" CHIEF_WAIT_BUDGET="$stub/budget-off.sh" CHIEF_WAIT_ORPHAN="$stub/off.sh" \
        WAIT_SWEEP_CMD="$stub/off.sh" WAIT_FOCUS_CMD="$stub/off.sh" CHIEF_WAIT_IDLE_SLOT_MIN=0 CHIEF_WAIT_DISPATCH_LOG="$w/dispatch.jsonl" \
        timeout "$secs" bash "$src/chief-wait.sh" "$inbox" --doc "$doc" --workers N1.md > "$out" 2>/dev/null
}
inbox_for() { mkdir -p "$w/$1/consoles"; : > "$w/$1/consoles/c.md"; printf '%s' "$w/$1/consoles/c.md"; }
bad=""

check() {
    write_doc "$2" > "$doc"
    local out="$w/$1.out" line
    arm "$(inbox_for "$1")" "$out" 10
    line="$(head -n1 "$out" | sed 's/ keys=DEMO-9401,.*//')"
    printf '   %s\n' "$line"
    case "$line " in *" $3 "*) ;; *) bad="$bad $1" ;; esac
}

echo "== 24 rows parked, one waiting"
check one-waiting 9424 'dispatchable=1 keys=DEMO-9425'
echo "== no pool-disposition line: every row counts"
check none-parked 0 'dispatchable=25'
echo "== all 25 rows parked: the underfilled fleet still wakes"
check all-parked 9425 'dispatchable=0'

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
