#!/usr/bin/env bash
# evidence: an UNDERFILLED wake that listed startable work and was followed by no launch, drafter run or pool-disposition wakes the chief once more naming the idle slots, and a written pool-disposition keeps it silent.
# not-shown: the real tick, the real next-dispatchable pool read and a live fleet; the tick, the dispatcher and the bank verdict are stubs
# not-shown: the launch and brief-drafter silencers, covered by the pool suite rows
set -u

src="$PWD/scripts/handover/chief-kit"
[ -f "$src/chief-wait.sh" ] || { echo "setup: chief-wait.sh is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-10033.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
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
        printf 'LOCAL\tDEMO-9001\tMedium\tv1\tfirst\tfiles=a.sh\nLOCAL\tDEMO-9003\tMedium\tv1\tfree\tfiles=c.sh\n# pool=2/7,LOW\n'
        case " $* " in *" --dispositions "*) printf '# disposition DEMO-9001 listed LOCAL\n# disposition DEMO-9003 listed LOCAL\n' ;; esac ;;
esac
EOF
cat > "$w/stub-jira/index.js" <<'EOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
chmod +x "$stub"/*.sh

doc="$w/chief.md"
printf '# chief\n\n## Live state\npool-disposition: DEMO-9001 question operator decision 268\n\n## Results\n' > "$doc"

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

echo "== a wake lists the startable work, then nothing launches or is dispositioned"
i1="$(inbox_for idle)"
arm "$i1" "$w/a1.out" 10
head -n1 "$w/a1.out" | sed 's/^/   first wake:  /'
arm "$i1" "$w/a2.out" 10
head -n1 "$w/a2.out" | sed 's/^/   second wake: /'
case "$(head -n1 "$w/a2.out")" in
    'WAKE idle-slots capacity=UNDERFILLED:7 dispatchable=1 '*) ;;
    *) bad="$bad no-second-wake" ;;
esac

echo "== the same sequence, with a pool-disposition written after the first wake"
i2="$(inbox_for disposed)"
arm "$i2" "$w/b1.out" 10
case "$(head -n1 "$w/b1.out")" in
    'WAKE underfilled '*'dispatchable=1 '*) ;;
    *) bad="$bad disposition-case-unarmed" ;;
esac
printf 'pool-disposition: DEMO-9002 question operator decision 268\n' >> "$doc"
rc=0
arm "$i2" "$w/b2.out" 4 || rc=$?
echo "   exit status $rc, $(wc -l < "$w/b2.out" | tr -d ' ') wake lines"
[ "$rc:$(cat "$w/b2.out")" = "124:" ] || bad="$bad disposition-woke"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
