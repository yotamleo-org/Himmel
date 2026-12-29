#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2086,SC2153,SC2129,SC2016,SC2119,SC2120,SC1091
# Promise: the fleet fill's plan-only run and its slots verb pick the right keys in the right order, stop on every unreadable input, write one running and one done ledger row, and reserve, brief and launch nothing.
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE FLEET_FILL_POOL_DEADLINE POOL_RC POOL_SLEEP FILL_POOL_CMD FLEET_FILL_ATTACH_TTL
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
FF_FILL="${FLEET_FILL_SH:-$HERE/fleet-fill.sh}"
START_S="$(date +%s)"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }

. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/fleet-fill-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
. "$HERE/testlib-fleet-fill.sh"
ff_setup
ff_wire

check "fixture: the record is under the fixture handover root" "$FF_HO/" "${FF_REC%%tester/*}"

ledger_shape() { jq -s -r '[.[].row] | join(",")' "$FF_LEDGER"; }
run_ids() { jq -s -r '[.[].run_id] | unique | length' "$FF_LEDGER"; }

holder_start() {
    printf '4242\n' > "$FF_LOCK"
    flock "$FF_LOCK" sleep 3 &
    HOLDER=$!
    local i=0
    while [ "$i" -lt 30 ]; do flock -n "$FF_LOCK" true 2>/dev/null || break; sleep 0.1; i=$((i + 1)); done
}
holder_stop() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; sleep 0.2; }

ff_reset_state
holder_start
before="$(ff_nrows)"
ff_plan
holder_stop
check "P-busy: a held lock gives fill=busy with the holder's pid" "fill=busy 4242" "$FF_OUT"
check "P-busy: exit 3" "3" "$FF_RC"
check "P-busy: the ledger is unchanged" "$before" "$(ff_nrows)"
ff_reset_state
ff_plan
lockpid="$(<"$FF_LOCK")" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
check "P-busy: the lock file holds the running fill's pid" "$(jq -r 'select(.row=="running") | .pid' "$FF_LEDGER")" "$lockpid"

ff_reset_state
ff_plan
n="$(ff_picks)"
[ "$n" -ge 1 ] && pass "P-planonly: at least one PICK row" || fail "P-planonly: at least one PICK row (got $n)"
has "P-planonly: the header names the run, the occupancy and the slack" "$FF_OUT" "# fill run=plan doc=$FF_DOC slots=occupied:18/40"
has "P-planonly: the header carries the deadline" "$FF_OUT" "deadline_picks="
lacks "P-planonly: no brief, preflight or manifest seam call" "$(ff_calls)" "CALLED"
check "P-planonly: no sheet" "0" "$(find "$FF_B" -name 'fill-sheet-*' | grep -c .)"
check "P-planonly: no handed-off row" "running,done" "$(ledger_shape)"
check "P-planonly: the station manifest is unchanged" "0" "$(jq '.workers | length' "$FF_MAN")"
has "P-planonly: the preflight read carries both locators and no launch intent" "$(ff_calls)" "preflight DOC=$FF_DOC MAN=$FF_MAN LAUNCH=unset"

ff_reset_state
ff_plan
check "P-ledger: one running then one done row" "running,done" "$(ledger_shape)"
check "P-ledger: one run_id" "1" "$(run_ids)"
check "P-ledger: both rows say run plan" '["plan"]' "$(jq -s -c '[.[].run] | unique' "$FF_LEDGER")"
check "P-ledger: the done row has a state" "true" "$(jq -s '.[1] | has("state")' "$FF_LEDGER")"
ff_reset_state; ff_env "FF_VERDICT=SKIPPED-BANK"
ff_plan
check "P-ledger: a STOP path writes the same two rows" "running,done" "$(ledger_shape)"
check "P-ledger: one run_id on the STOP path" "1" "$(run_ids)"
check "P-ledger: the STOP path's done row says run plan" '["plan"]' "$(jq -s -c '[.[].run] | unique' "$FF_LEDGER")"

PCRE='(>>?|\btee\b( -a)?) *\S*fill-ledger|fill-ledger[^,)]*, *[\x27"][aw+]'
found="$(git -C "$REPO_ROOT" grep -nP --untracked "$PCRE" -- scripts ':!scripts/handover/chief-kit/fleet-fill.sh' ':!**/test-*' ':!**/testlib-*' 2>/dev/null)"  # gnu-ok: the plan's row names this PCRE grep
check "P-ledger-writer: no other script writes the ledger" "" "$found"
MR="$WORK/mutant-repo"; mkdir -p "$MR/scripts"
git -C "$MR" init -q
printf "open('fill-ledger.jsonl', 'a')\n" > "$MR/scripts/x.py"
git -C "$MR" add scripts/x.py
mfound="$(git -C "$MR" grep -nP "$PCRE" -- scripts ':!scripts/handover/chief-kit/fleet-fill.sh' ':!**/test-*' ':!**/testlib-*' 2>/dev/null)"  # gnu-ok: the plan's row names this PCRE grep
has "P-ledger-writer: the mutant writer is found" "$mfound" "fill-ledger.jsonl"

ff_reset_state
before="$(ff_nrows)"
ff_run --doc "$FF_DOC" --bogus
check "P-usage: a bad flag exits 2" "2" "$FF_RC"
check "P-usage: no ledger row" "$before" "$(ff_nrows)"
check "P-usage: the lock was never taken" "no" "$([ -e "$FF_LOCK" ] && echo yes || echo no)"
ff_run --plan-only
check "P-usage: no doc exits 2" "2" "$FF_RC"
ff_reset_state; ff_env "FLEET_FILL_ATTACH_TTL=900"
ff_plan
check "P-ttl: an attach TTL of 900 s exits 2" "2" "$FF_RC"
check "P-ttl: with no ledger row" "0" "$(ff_nrows)"

ff_reset_state; ff_env "FF_VERDICT=SKIPPED-BANK"
ff_plan
has "P-bank: STOP budget" "$FF_OUT" "STOP budget"
check "P-bank: exit 3" "3" "$FF_RC"
check "P-bank: no PICK" "0" "$(ff_picks)"
lacks "P-bank: no reservation call" "$(ff_calls)" "CALLED"

for m in shadow paused; do
    ff_reset_state; ff_fleet 22 40 "$m"
    ff_plan
    has "P-shadow: mode $m stops" "$FF_OUT" "STOP paused $m"
    check "P-shadow: mode $m exits 3" "3" "$FF_RC"
done

for line in "" "bank-preflight: FLEET ?/50" \
    "bank-preflight: FLEET native=0 t3=? mode=active total=7/50" \
    "bank-preflight: FLEET native=0 t3=1 pending=0 ciwait=0 held=0 mode=? total=7/50" \
    "bank-preflight: FLEET native=0 t3=1 pending=0 ciwait=0 held=0 mode=active occupied=7/40 total=7/40"; do
    ff_reset_state; ff_fleet_raw "$line"
    ff_plan
    has "P-census: '${line:0:40}' stops census-unknown" "$FF_OUT" "STOP census-unknown"
    check "P-census: exit 3" "3" "$FF_RC"
done

ff_reset_state; ff_fleet 0
ff_plan
has "P-full-read: slack 0 stops full" "$FF_OUT" "STOP full"
check "P-full-read: exit 0" "0" "$FF_RC"
check "P-full-read: no PICK" "0" "$(ff_picks)"

ff_reset_state; ff_env "POOL_RC=1"
ff_plan
has "P-poolunread: STOP pool-unread" "$FF_OUT" "STOP pool-unread"
check "P-poolunread: exit 3" "3" "$FF_RC"
check "P-poolunread: no PICK" "0" "$(ff_picks)"

ff_reset_state
ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "# overlap unknown PR 12" "# why ACME-301 listed LOCAL tier 1"
ff_plan
has "P-unknown: STOP overlap-unknown with the holder" "$FF_OUT" "STOP overlap-unknown PR 12"
check "P-unknown: exit 3" "3" "$FF_RC"
check "P-unknown: no PICK" "0" "$(ff_picks)"

ff_reset_state; ff_fleet 5
ff_pool_raw "$(ff_row ACME-301 scripts/shared.sh)" "$(ff_row ACME-302 scripts/shared.sh)" "$(ff_row ACME-303 scripts/c.sh)" \
    "# overlap ACME-302 scripts/shared.sh with listed ACME-301" "# why ACME-301 listed LOCAL tier 1" "# why ACME-302 listed LOCAL tier 1" "# why ACME-303 listed LOCAL tier 1"
ff_plan
check "P-pair: the first of a sharing pair is picked, the third too" "ACME-301 ACME-303" "$(ff_pick_keys)"
has "P-pair: the second is SKIP collides with the first" "$FF_OUT" "SKIP ACME-302 collides ACME-301"

ff_reset_state; ff_fleet 5
printf 'scripts/f-301.sh\tACME-777\tN1\tclaim\t-\talive\n' > "$WORK/holds.tsv"
ff_env "FF_HOLDS_TSV=$WORK/holds.tsv"
ff_pool_write 301 302
ff_plan
has "P-holder: a file a live worker holds is SKIP collides with the holder" "$FF_OUT" "SKIP ACME-301 collides ACME-777"
check "P-holder: the other key is picked" "ACME-302" "$(ff_pick_keys)"

mkchain() { printf '[{"name":"%s","steps":[%s]}]\n' "$1" "$2" > "$FF_B/focus-chains.json"; }
S3="{\"key\":\"ACME-311\",\"wave\":0},{\"key\":\"ACME-312\",\"wave\":0},{\"key\":\"ACME-313\",\"wave\":1}"
ff_reset_state; ff_fleet 4; ff_doc_plain "complete-chain: c1 share=2"; mkchain c1 "$S3"
ff_pool_write 301 302 303 311 312 313
ff_plan
check "P-chain: the two wave-0 steps first, then the line order" "ACME-311 ACME-312 ACME-301 ACME-302" "$(ff_pick_keys)"
has "P-chain: the header" "$FF_OUT" "# chain c1 share=2 live=0 reserve=2 ready=3"

ff_reset_state; ff_fleet 4; ff_doc_plain "complete-chain: c1 share=2"; mkchain c1 "$S3"
ff_pool_write 301 302 303 311 312 313
ff_slots 5 6 "$(ff_slot_row occupied ACME-311)"
ff_plan
check "P-chain-live: one live c1 worker leaves one reserved pick" "1" "$(printf '%s\n' "$FF_OUT" | grep -c '^PICK .*reserve=chain:c1')"
has "P-chain-live: the header counts the live worker" "$FF_OUT" "live=1 reserve=1"

ff_reset_state; ff_fleet 23 30; ff_doc_plain "complete-chain: c1 share=10" "complete-chain: c2 share=10" "complete-chain: c3 share=10"
printf '[{"name":"c1","steps":[{"key":"ACME-311","wave":0}]},{"name":"c2","steps":[{"key":"ACME-312","wave":0}]},{"name":"c3","steps":[{"key":"ACME-313","wave":0}]}]\n' > "$FF_B/focus-chains.json"
ff_pool_write 301 311 312 313
ff_plan
has "P-chain-clamp: the second chain is cut to 5" "$FF_OUT" "WARN chain-share-clamped c2 share=5/10"
has "P-chain-clamp: the third is left with 0" "$FF_OUT" "WARN chain-share-clamped c3 share=0/10"
lacks "P-chain-clamp: the third reserves nothing" "$FF_OUT" "reserve=chain:c3"

ff_reset_state; ff_fleet 4; ff_doc_plain "complete-chain: c1 share=2"; mkchain c1 "{\"key\":\"ACME-311\",\"wave\":0},{\"key\":\"ACME-312\",\"wave\":0}"
ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "$(ff_row ACME-311 scripts/b.sh)" "$(ff_row ACME-312 scripts/c.sh)" "$(ff_row ACME-302 scripts/d.sh)" \
    "# overlap ACME-311 scripts/b.sh with open PR 5" "# overlap ACME-312 scripts/c.sh with open PR 6" \
    "# why ACME-301 listed LOCAL tier 1" "# why ACME-311 listed LOCAL tier 1" "# why ACME-312 listed LOCAL tier 1" "# why ACME-302 listed LOCAL tier 1"
ff_plan
check "P-chain-stalled: picks in line order" "ACME-301 ACME-302" "$(ff_pick_keys)"
lacks "P-chain-stalled: no chain reserve" "$FF_OUT" "reserve=chain"
has "P-chain-stalled: one SKIP per step" "$FF_OUT" "SKIP ACME-311 collides open PR 5"
has "P-chain-stalled: the second step too" "$FF_OUT" "SKIP ACME-312 collides open PR 6"

ff_reset_state; ff_doc_plain "complete-chain: c1"; mkchain c1 ""
ff_plan
has "P-chain-complete: WARN chain-complete" "$FF_OUT" "WARN chain-complete c1"
lacks "P-chain-complete: no chain reserve" "$FF_OUT" "reserve=chain"

ff_reset_state; ff_doc_plain "complete-chain: c1"; rm -f "$FF_B/focus-chains.json"
ff_plan
has "P-chains-unread: no chains file stops" "$FF_OUT" "STOP chains-unread c1"
check "P-chains-unread: exit 3" "3" "$FF_RC"
check "P-chains-unread: no PICK" "0" "$(ff_picks)"
ff_reset_state; ff_doc_plain "complete-chain: zz"; printf '[]\n' > "$FF_B/focus-chains.json"
ff_plan
has "P-chains-unread: an unknown id stops" "$FF_OUT" "STOP chains-unread zz"

ff_reset_state; : > "$FF_POOL_LOG"
ff_fleet_raw "bank-preflight: FLEET native=0 claudex=0 openrouter=0 reserved=0 t3=10 pending=0 ciwait=0 held=0 mode=active occupied=10/60 slack=40 total=10/50"
ff_plan
has "P-top: slack 40 reads the pool with --top 80" "$(<"$FF_POOL_LOG")" "--top 80" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
has "P-cap-warn: a target of 60 over a cap of 50 warns" "$FF_OUT" "WARN cap-below-target target=60 cap=50"
ff_reset_state; : > "$FF_POOL_LOG"; ff_fleet 23
ff_plan
has "P-top: slack 23 reads the pool with --top 50" "$(<"$FF_POOL_LOG")" "--top 50" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
lacks "P-cap-warn: a target of 40 does not warn" "$FF_OUT" "cap-below-target"

ff_reset_state; ff_doc_plain
ff_fleet_raw "bank-preflight: FLEET native=0 claudex=0 openrouter=0 reserved=0 t3=1 pending=0 ciwait=0 held=0 mode=active occupied=35/40 slack=5 total=7/50"
ff_plan
check "P-slack-source: the slack is read, never computed: 5 picks" "5" "$(ff_picks)"

ff_reset_state; ff_pool_write 301 302
printf '%s\n' '{"refusal":"x"}' > /dev/null
printf 'ACME-301\nACME-302\n' > "$FF_STUBS/refuse-keys"
ff_plan
has "P-supplyshort: every row skipped stops supply-short" "$FF_OUT" "STOP supply-short"
check "P-supplyshort: exit 0" "0" "$FF_RC"
ff_reset_state; ff_pool_write
ff_plan
has "P-supplyshort: an empty pool is the same" "$FF_OUT" "STOP supply-short"
check "P-supplyshort: the done row says supply-short" "supply-short" "$(jq -s -r '.[-1].state' "$FF_LEDGER")"

ff_reset_state; ff_doc_plain "pool-disposition: ACME-301 park"; ff_pool_write 301 302
ff_plan
has "P-parked: SKIP parked" "$FF_OUT" "SKIP ACME-301 parked"
check "P-parked: the other key is picked" "ACME-302" "$(ff_pick_keys)"

ff_reset_state; ff_doc_plain "queue: #1 PR one | ACME-302 HELD wake=pr:5700 resume=/abs/R.md || ACME-303 later"; ff_pool_write 301 302
ff_plan
has "P-held-queue: SKIP held-queue with the trigger" "$FF_OUT" "SKIP ACME-302 held-queue pr:5700"
check "P-held-queue: the other key is picked" "ACME-301" "$(ff_pick_keys)"

ff_reset_state
ff_pool_raw "$(ff_row ACME-303 scripts/s.sh)" "$(FF_T SERIES LOCAL ACME-304,ACME-305 High v1.0.1 files=scripts/s2.sh)" "# why ACME-303 listed LOCAL tier 1"
ff_plan
has "P-series: SKIP series" "$FF_OUT" "SKIP ACME-304 series"

ff_reset_state; ff_pool_write 301 302; ff_env "FF_BADNAME=acme-301"
ff_plan
has "P-badname: SKIP bad-branch-name with the reason" "$FF_OUT" "SKIP ACME-301 bad-branch-name"
check "P-badname: the other key is picked" "ACME-302" "$(ff_pick_keys)"

ff_reset_state; ff_pool_write 301 302; rm -f "$FF_MIRROR/ACME-301.md"
ff_plan
has "P-mirror-unread: SKIP mirror-unread" "$FF_OUT" "SKIP ACME-301 mirror-unread"
check "P-mirror-unread: the other key is picked" "ACME-302" "$(ff_pick_keys)"

ff_reset_state
ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "$(ff_row ACME-302 scripts/b.sh)" "# why ACME-301 listed LOCAL tier 1"
ff_plan
has "P-tier-unread: a listed key with no why line" "$FF_OUT" "SKIP ACME-302 tier-unread"

ff_reset_state; ff_doc_plain; rm -f "$FF_B/fleet-control.json"
ff_fleet_raw "bank-preflight: FLEET native=0 claudex=0 openrouter=0 reserved=0 t3=0 pending=0 ciwait=0 held=0 mode=unmanaged slack=13 total=37/50"
ff_plan
check "P-unmanaged: 13 picks against cap - total" "13" "$(ff_picks)"
has "P-unmanaged: WARN unmanaged on stderr" "$FF_ERR" "WARN unmanaged"

ff_reset_state
SHIMS="$WORK/shims"; mkdir -p "$SHIMS"
for c in python3 flock git jq date bash env timeout node; do ln -sf "$(command -v $c)" "$SHIMS/$c"; done
FF_PATH="$SHIMS"
ff_plan
FF_PATH=""
unset FF_PATH
n="$(ff_picks)"
[ "$n" -ge 1 ] && pass "P-commands: a PICK row with only the allowed command names on PATH" || fail "P-commands: a PICK row with only the allowed command names on PATH (got $n; err: $FF_ERR)"
lacks "P-commands: no command was missing" "$FF_ERR" "command not found"

cat > "$WORK/pyopen-wrapper.py" <<'PYEOF'
import os, runpy, sys
script = sys.argv[1]
argv = [script] + sys.argv[2:]
files, dirs = set(), []
for a in argv[1:]:
    if a.startswith('/'):
        if os.path.isdir(a):
            dirs.append(a.rstrip('/'))
        else:
            files.add(a)
interp = [p for p in {sys.prefix, sys.base_prefix, sys.exec_prefix} | set(sys.path) if p]
bad, state = [], {'on': True}
def hook(event, args):
    if event == 'open' and state['on'] and isinstance(args[0], (str, bytes)):
        p = os.fsdecode(args[0])
        if not p.startswith('/'):
            p = os.path.abspath(p)
        if p in files or p == script or p == os.devnull or '__pycache__' in p or p.endswith(('.py', '.pyc', '.so')):
            return
        if any(p == d or p.startswith(d + '/') for d in dirs) or any(p.startswith(i) for i in interp):
            return
        bad.append(p)
    if event == 'os.listdir':
        pass
sys.addaudithook(hook)
def raising(*a):
    raise RuntimeError('loadavg read')
os.getloadavg = raising
code = 0
try:
    sys.argv = argv
    runpy.run_path(script, run_name='__main__')
except SystemExit as e:
    code = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
finally:
    state['on'] = False
    with open(os.environ['PYOPEN_LOG'], 'a') as f:
        f.write('START %s\n' % os.path.basename(script))
        for p in bad:
            f.write('BAD %s\n' % p)
sys.exit(code)
PYEOF
ff_reset_state; : > "$WORK/pyopen.log"
ff_env "PYOPEN_LOG=$WORK/pyopen.log" "FLEET_FILL_PLAN_CMD=python3 -I $WORK/pyopen-wrapper.py $HERE/fill_plan.py"
ff_plan
n="$(ff_picks)"
[ "$n" -ge 1 ] && pass "P-pyopen: a PICK row under the audit hook" || fail "P-pyopen: a PICK row under the audit hook (got $n; err: $FF_ERR)"
has "P-pyopen: the hook saw fill_plan.py start" "$(<"$WORK/pyopen.log")" "START fill_plan.py"
lacks "P-pyopen: no open outside argv, /proc or /sys" "$(<"$WORK/pyopen.log")" "BAD "

NOLOAD='/proc|/sys|loadavg|pressure|cpu\.stat|vmstat|mpstat|nproc|uptime'
found="$(git -C "$REPO_ROOT" grep -nE --untracked "$NOLOAD" -- scripts/handover/chief-kit/fleet-fill.sh 2>/dev/null)"
check "P-noload: fleet-fill.sh reads no station load" "" "$found"
printf 'cat /proc/loadavg\n' > "$MR/scripts/y.sh"
git -C "$MR" add scripts/y.sh
check "P-noload: the mutant copy is found" "1" "$(git -C "$MR" grep -nE "$NOLOAD" -- scripts/y.sh | grep -c .)"

ff_reset_state; ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "$(ff_row ACME-302 scripts/a.sh)" "# why ACME-301 listed LOCAL tier 1" "# why ACME-302 listed LOCAL tier 1"
ff_fleet 3
printf '[{"name":"cA","steps":[{"key":"ACME-301","wave":0}]},{"name":"cB","steps":[{"key":"ACME-302","wave":0},{"key":"ACME-399","wave":1}]}]\n' > "$FF_B/focus-chains.json"
ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "$(ff_row ACME-302 scripts/b.sh)" "# why ACME-301 listed LOCAL tier 1" "# why ACME-302 listed LOCAL tier 1"
ff_plan
check "P-weight: at equal rank the key of the heavier chain goes first" "ACME-302 ACME-301" "$(ff_pick_keys)"

ff_reset_state; ff_pool_write 301 302
ff_plan
has "P-route: the PICK carries the stub answer's model and effort" "$FF_OUT" "ACME-301 build model=claude-sonnet-5-5 effort=high"
has "P-route: the ask carries the kind, the ticket and the files" "$(ff_calls)" "route ask --kind build --ticket ACME-301 --files scripts/f-301.sh"
lacks "P-route: no ask passes --estimate" "$(ff_calls)" "--estimate"
printf 'ACME-301\n' > "$FF_STUBS/refuse-keys"
ff_plan
has "P-route: a refused ask is SKIP route-refused" "$FF_OUT" "SKIP ACME-301 route-refused"
ff_reset_state
ff_pool_raw "$(FF_T DESIGN ACME-310 NO-SPEC High v1.0.1 'needs a spec' files=-)" "# why ACME-310 listed DESIGN tier 1"
ff_plan
has "P-route: a DESIGN row is a design pick on its own route answer" "$FF_OUT" "ACME-310 design model=claude-opus-5-5 effort=high"

ff_reset_state; ff_pool_write 301
printf '{"model":"claude-sonnet-5-5","effort":"medium","lane":"sonnet","provider":"anthropic"}\n' > "$FF_STUBS/ask-build.json"
printf '{"model":"claude-sonnet-5-5","effort":"high","lane":"sonnet","provider":"anthropic"}\n' > "$FF_STUBS/ask-build.nofiles.json"
printf 'high xhigh max\n' > "$FF_STUBS/verify-ok"
ff_plan
has "P-guard-verify: the effort is raised to the guard's" "$FF_OUT" "model=claude-sonnet-5-5 effort=high"
has "P-guard-verify: the PICK records the raise" "$FF_OUT" "effort_raised=medium->high guard-verify"
check "P-guard-verify: the second ask carries no --files" "1" "$(ff_calls | grep -c '^route ask --kind build$')"
lacks "P-guard-verify: no ask carries --estimate" "$(ff_calls)" "--estimate"
printf 'max\n' > "$FF_STUBS/verify-ok"
ff_plan
has "P-guard-verify: a second refusal is SKIP route-refused guard-verify" "$FF_OUT" "SKIP ACME-301 route-refused guard-verify"
printf 'high xhigh max\n' > "$FF_STUBS/verify-ok"
printf '{"model":"claude-opus-5-5","effort":"high","lane":"opus","provider":"anthropic"}\n' > "$FF_STUBS/ask-build.nofiles.json"
ff_plan
has "P-guard-verify: another model in the no-estimate answer is SKIP route-refused guard-verify" "$FF_OUT" "SKIP ACME-301 route-refused guard-verify"
printf '{"model":"gpt-5.5","effort":"medium","lane":"codex","provider":"codex"}\n' > "$FF_STUBS/ask-build.json"
printf '{"model":"gpt-5.5","effort":"high","lane":"codex","provider":"codex"}\n' > "$FF_STUBS/ask-build.nofiles.json"
: > "$FF_LOG"
ff_plan
has "P-guard-verify: a codex pick's verify names --instance codex" "$(ff_calls)" "--instance codex"

ff_reset_state; ff_doc_plain "fill-tier: ACME-301 opus tier-x: it needs the deep route" "fill-tier: ACME-302 garbage"; ff_pool_write 301 302
ff_plan
has "P-tier-ruling: the ask carries the authority" "$(ff_calls)" "--authority tier-line:tier-x"
has "P-tier-ruling: a malformed line is SKIP tier-ruling-unreadable" "$FF_OUT" "SKIP ACME-302 tier-ruling-unreadable"

ff_reset_state; ff_fleet 23
ff_plan
check "P-record-order: 23 PICK rows" "23" "$(ff_picks)"
check "P-record-order: reserves first, then the line order, overlay before plan" \
    "ACME-211 ACME-221 ACME-231 ACME-241 ACME-251 ACME-261 ACME-101 ACME-102 ACME-103 ACME-104 ACME-212 ACME-222 ACME-232 ACME-242 ACME-252 ACME-262 ACME-301 ACME-302 ACME-303 ACME-304 ACME-305 ACME-306 ACME-307" "$(ff_pick_keys)"

OVN='null'
mkrecord() {
    printf '{"plan":{"buckets":[%s]},"overlay":%s}\n' "$1" "$2" > "$WORK/cand.json"
    python3 -I - "$HERE" "$FF_REC" "$WORK/cand.json" <<'PYEOF'
import json, sys
sys.path.insert(0, sys.argv[1])
import fill_order as fo
cand = json.load(open(sys.argv[3], encoding='utf-8'))
rec = {'rev': 1, 'prev': '', 'confirm': fo.confirm_code(0, cand), 'at': '2026-12-10T00:00:00Z', 'by': 'tester', 'decision': 1,
       'words': 'fixture order', 'yes': 'yes', 'plan': cand['plan'], 'overlay': cand['overlay']}
open(sys.argv[2], 'w', encoding='utf-8').write(json.dumps(rec, separators=(',', ':'), ensure_ascii=False) + '\n')
PYEOF
}
deep=""; deepkeys=""
for t in 1 2 3 4 5 6; do
    w=""; for y in 1 2 3 4 5; do w="$w${w:+,}[\"ACME-4$t$y\"]"; deepkeys="$deepkeys 4$t$y"; done
    deep="$deep${deep:+,}{\"id\":\"p$t\",\"title\":\"P$t\",\"waves\":[$w]}"
done
mkrecord "$deep" null
FO_SAVE="$FF_FO"
ff_reset_state; ff_fleet 10; ff_pool_write $deepkeys
for k in $deepkeys; do ff_mirror_one "ACME-$k"; done
ff_plan
check "P-floor: one floor pick per plan track, then four in line order" "ACME-411 ACME-421 ACME-431 ACME-441 ACME-451 ACME-461 ACME-412 ACME-413 ACME-414 ACME-415" "$(ff_pick_keys)"
check "P-floor: six reserve=floor rows" "6" "$(printf '%s\n' "$FF_OUT" | grep -c 'reserve=floor')"

ff_record
ff_reset_state; ff_fleet 10; ff_pool_write 101 102 103 104 211 212 221 222 231 232 241 242 251 252 261 262
ff_plan
check "P-floor-overlay: six plan floor picks, then four overlay keys in line order" "ACME-211 ACME-221 ACME-231 ACME-241 ACME-251 ACME-261 ACME-101 ACME-102 ACME-103 ACME-104" "$(ff_pick_keys)"
check "P-floor-overlay: no floor pick for an overlay track" "0" "$(printf '%s\n' "$FF_OUT" | grep -c 'reserve=floor track=ov-')"

ff_reset_state; ff_fleet 10; ff_pool_raw "$(ff_row ACME-101 scripts/a.sh)" "$(ff_row ACME-102 scripts/b.sh)" "$(ff_row ACME-211 scripts/c.sh)" \
    "# overlap ACME-211 scripts/c.sh with open PR 9" "# why ACME-101 listed LOCAL tier 1" "# why ACME-102 listed LOCAL tier 1" "# why ACME-211 listed LOCAL tier 1"
printf 'ACME-101\n' > "$FF_STUBS/refuse-keys"
ff_plan
check "P-skip-noreserve: a skipped key takes no reserve and no floor" "ACME-102" "$(ff_pick_keys)"
lacks "P-skip-noreserve: the plan track draws no floor slot" "$FF_OUT" "reserve=floor"

ff_reset_state; ff_fleet 10; ff_pool_write 211 212 221 222
ff_slots 5 6 "$(ff_slot_row occupied ACME-212)"
ff_plan
check "P-occupied-track: the track with an occupied row draws no floor slot" "0" "$(printf '%s\n' "$FF_OUT" | grep -c 'reserve=floor track=pa')"
has "P-occupied-track: the other plan tracks still draw one" "$FF_OUT" "reserve=floor track=pb"

seed_done() {
    printf '{"row":"running","run_id":"aaaa00000001","ts":1,"run":"prepare","doc":"%s","pid":1}\n' "$FF_DOC" >> "$FF_LEDGER"
    printf '{"row":"done","run_id":"aaaa00000001","ts":2,"run":"prepare","doc":"%s","state":"attached","picks":[{"key":"ACME-101","label":"N1","track":"ov-a","wave":1,"state":"bound thr-1"}]%s}\n' "$FF_DOC" "${1:-}" >> "$FF_LEDGER"
}
ff_reset_state; ff_fleet 3; ff_pool_write 102 103 104 301 302
ff_slots 5 6 "$(ff_slot_row ci-wait ACME-101)"
seed_done
ff_plan
check "P-refill: the first pick is the freed track's next key" "ACME-102" "$(ff_pick_keys | cut -d' ' -f1)"
has "P-refill: it is a refill reserve" "$FF_OUT" "reserve=refill track=ov-a"
check "P-refill: the done row records refilled_by" "ACME-102" "$(jq -s -r '.[-1].refilled[0].by' "$FF_LEDGER")"
ff_reset_state; ff_fleet 3; ff_pool_write 102 103 104 301 302
ff_slots 5 6 "$(ff_slot_row ci-wait ACME-101)"
seed_done ',"refilled":[{"key":"ACME-101","by":"ACME-102"}]'
ff_plan
check "P-refill-once: the fill still picks, line order, ACME-102 first" "ACME-102" "$(ff_pick_keys | cut -d' ' -f1)"
lacks "P-refill-once: a freed slot already refilled is not refilled again" "$FF_OUT" "reserve=refill"

ff_reset_state; ff_pool_write 211 212 221
printf '# drop ACME-211 held by fill-order r1: bucket pa (waits on operator)\n' > "$WORK/held.txt"
ff_pool_raw "$(ff_row ACME-212 scripts/b.sh)" "$(ff_row ACME-221 scripts/c.sh)" "# drop ACME-211 held by fill-order r1: bucket pa (waits on operator)" \
    "# why ACME-212 listed LOCAL tier 1" "# why ACME-221 listed LOCAL tier 1"
ff_plan
has "P-track-held: the reader's SKIP passes through" "$FF_OUT" "SKIP ACME-211 track-held pa waits on operator"
lacks "P-track-held: no reserve for the held track" "$FF_OUT" "reserve=floor track=pa"

ff_reset_state
ff_pool_raw "# drop ACME-211 held by fill-order r1: bucket pa (w1)" "# drop ACME-221 held by fill-order r1: bucket pb (w2)"
ff_plan
has "P-held-only: supply-short names the held tracks" "$FF_OUT" "STOP supply-short picks=0 slack=22 held-tracks=pa,pb"
has "P-held-only: one OPERATOR-ASK per held track" "$FF_OUT" "OPERATOR-ASK fill-order pa w1 release-to-fill"
has "P-held-only: the second track too" "$FF_OUT" "OPERATOR-ASK fill-order pb w2 release-to-fill"

ff_reset_state; ff_pool_write 301
ff_set_fo "# fill-order unreadable /nowhere"
ff_plan
has "P-fill-order: unreadable stops" "$FF_OUT" "STOP fill-order-unread"
ff_set_fo "# fill-order absent /nowhere"
ff_plan
has "P-fill-order: absent in a managed bucket stops" "$FF_OUT" "STOP fill-order-absent"
check "P-fill-order: exit 3" "3" "$FF_RC"
{ cat "$FF_REC"; printf 'not json\n'; } > "$WORK/stale-record.jsonl"
ff_pool_write 301
ff_set_fo "# fill-order stale r1 $WORK/stale-record.jsonl overlay=emergency"
ff_plan
has "P-fill-order: a stale record is a WARN in the output" "$FF_OUT" "WARN fill-order-stale"

ff_reset_state; ff_fleet 1
ff_pool_raw "$(ff_row ACME-301 scripts/a.sh)" "$(FF_T LOCAL ACME-302 High v1.0.1 'proof row' files=- proof)" "# why ACME-301 listed LOCAL tier 1" "# why ACME-302 listed LOCAL tier 1"
ff_plan
check "P-proof-noslot: one PICK for the fresh row" "ACME-301" "$(ff_pick_keys)"
has "P-proof-noslot: the proof row is a PROOF line" "$FF_OUT" "PROOF ACME-302 start a proof worker in T3"
check "P-proof-noslot: the run spent one slot" "1" "$(jq -s -r '.[-1].picks | length' "$FF_LEDGER")"

ff_reset_state; ff_fleet 1
ff_pool_raw "$(FF_T RESUME ACME-110 Medium v1.0.1 checkpointed files=- 'status=To Do' last=- 'brief=/b/resume-110.md')" "$(ff_row ACME-301 scripts/a.sh)" "# why ACME-301 listed LOCAL tier 1"
ff_plan
has "P-resume-doc: the RESUME-DOC line reaches the summary" "$FF_OUT" "RESUME-DOC ACME-110 /b/resume-110.md"
check "P-resume-doc: it spends no slot" "ACME-301" "$(ff_pick_keys)"

ff_reset_state; ff_pool_write 301 302
printf '{"row":"running","run_id":"aaaa00000001","ts":1,"run":"prepare","doc":"%s","pid":1}\n' "$FF_DOC" >> "$FF_LEDGER"
printf '{"row":"handed-off","run_id":"aaaa00000001","ts":2,"run":"prepare","doc":"%s","sealed_at":2,"picks":[{"key":"ACME-301","label":"N1","state":"reserved"}]}\n' "$FF_DOC" >> "$FF_LEDGER"
ff_plan
has "P-dedupe: a reserved pick of an open run is SKIP in-work with the run" "$FF_OUT" "SKIP ACME-301 in-work aaaa00000001"
check "P-dedupe: the other key is picked" "ACME-302" "$(ff_pick_keys)"

ff_reset_state; ff_pool_write 301 302; ff_manifest_row "$FF_SCMAN" ACME-301 N1 t3 pending
ff_plan
has "P-dedupe-sub: a row of a sub-chief's manifest is SKIP in-work with the manifest" "$FF_OUT" "SKIP ACME-301 in-work $FF_SCMAN"

ff_reset_state; ff_fleet 10; ff_env "FF_CEILING=100" "FF_COUNT=97"
ff_plan
check "P-worktree: headroom 3 gives 3 picks" "3" "$(ff_picks)"
has "P-worktree: and the warning" "$FF_OUT" "WARN worktree-ceiling headroom=3"
ff_env "FF_COUNT=100"
ff_plan
has "P-worktree: headroom 0 is supply-short worktree-ceiling" "$FF_OUT" "supply-short picks=0 slack=10 worktree-ceiling"
ff_reset_state; ff_env "FF_WT_FAIL=1"
ff_plan
has "P-worktree-unread: a failing worktree command stops" "$FF_OUT" "STOP worktree-unread"
check "P-worktree-unread: exit 3" "3" "$FF_RC"

mkdir -p "$WORK/pb-build" "$WORK/pb-parked"
printf '{"policy":{"HIMMEL_BUILD_WIP_CAP":33}}\n' > "$WORK/pb-build/config.json"
printf '{"policy":{"HIMMEL_PARKED_PR_CAP":4}}\n' > "$WORK/pb-parked/config.json"
ff_reset_state; ff_fleet 10
ff_plan
check "P-pool-budget: the built-in build cap cuts no fill the operator's target allows" "10" "$(ff_picks)"
has "P-pool-budget: it warns with the count" "$FF_OUT" "WARN build-wip-cap build=30/20 source=default not-enforced"
ff_env "HIMMEL_CONFIG_DIR=$WORK/pb-build"
ff_plan
check "P-pool-budget: a configured build cap of 33 with 30 building gives 3 picks" "3" "$(ff_picks)"
has "P-pool-budget: the warning names the cap and its source" "$FF_OUT" "WARN build-wip-cap build=30/33 source=config room=3"
has "P-pool-budget: the deadline counts the capped picks" "$FF_OUT" "deadline_picks=3"
lacks "P-pool-budget: 4 parked of 30 is no warning" "$FF_OUT" "parked-pr-cap"
ff_reset_state; ff_fleet 10; ff_env "HIMMEL_BUILD_WIP_CAP=30"
ff_plan
has "P-pool-budget: a full configured build pool is supply-short build-wip-cap" "$FF_OUT" "supply-short picks=0 slack=10 build-wip-cap"
ff_reset_state; ff_fleet 10; ff_env "HIMMEL_CONFIG_DIR=$WORK/pb-parked"
ff_plan
has "P-pool-budget: a full parked pool is a warning" "$FF_OUT" "WARN parked-pr-cap parked=4/4 source=config"
check "P-pool-budget: a full parked pool stops no launch" "10" "$(ff_picks)"
ff_reset_state; ff_env "FLEET_FILL_BUDGET_CMD=false"
ff_plan
has "P-pool-budget-unread: a failing budget command stops" "$FF_OUT" "STOP pool-budget-unread"
check "P-pool-budget-unread: exit 3" "3" "$FF_RC"

FF_WTC="$HERE/../../lib/worktree-ceiling.sh"
mkdir -p "$WORK/wt-off" "$WORK/wt-on" "$WORK/wt-git"
printf '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}\n' > "$WORK/wt-on/config.json"
ff_reset_state; ff_fleet 10
ff_env "FLEET_FILL_WORKTREE_CMD=bash $FF_WTC" "HIMMEL_CONFIG_DIR=$WORK/wt-off" "HIMMEL_WORKTREE_CEILING=0"
ff_plan
check "P-worktree-real: guard off ignores a zero ceiling" "10" "$(ff_picks)"
ff_env "HIMMEL_CONFIG_DIR=$WORK/wt-on"
ff_plan
has "P-worktree-real: guard on throttles to the ceiling" "$FF_OUT" "supply-short picks=0 slack=10 worktree-ceiling"
printf '#!/bin/sh\ncase " $* " in *" worktree list "*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$WORK/wt-git/git"
chmod +x "$WORK/wt-git/git"
ff_reset_state; ff_env "FLEET_FILL_WORKTREE_CMD=bash $FF_WTC" "HIMMEL_CONFIG_DIR=$WORK/wt-on"
FF_PATH="$WORK/wt-git:$PATH" ff_plan
FF_PATH=""
has "P-worktree-real: an unreadable worktree list stops" "$FF_OUT" "STOP worktree-unread"
check "P-worktree-real: exit 3" "3" "$FF_RC"

ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_run --doc "$FF_SCDOC" --workers-from "$FF_SCMAN" --parent "$FF_DOC" --plan-only
check "P-subchief: a sub-chief with k=6 and 4 occupied has slack 2" "2" "$(ff_picks)"

ff_reset_state; ff_fleet 10; ff_slots 20 4
ff_plan
check "P-station-share: the station keeps its own share: slack 8" "8" "$(ff_picks)"

ff_reset_state; ff_doc "subchief: bad slots=abc"
ff_plan
has "P-subchief-unread: a malformed line stops" "$FF_OUT" "STOP subchief-unread"
ff_reset_state; ff_doc_plain "subchief: other slots=6 doc=$WORK/other.md"
ff_run --doc "$FF_SCDOC" --workers-from "$FF_SCMAN" --parent "$FF_DOC" --plan-only
has "P-subchief-unread: no line for this doc under --parent stops" "$FF_OUT" "STOP subchief-unread"
ff_reset_state; ff_doc_plain "subchief: big slots=41 doc=$FF_SCDOC"
ff_plan
has "P-subchief-unread: a sum of 41 at target 40 stops" "$FF_OUT" "STOP subchief-unread"
check "P-subchief-unread: exit 3" "3" "$FF_RC"

ff_reset_state; ff_fleet 10; ff_slots 5 0; ff_doc_plain "subchief: sc9 slots=6 doc=$FF_SCDOC tracks=pa,pb"
ff_run --doc "$FF_SCDOC" --workers-from "$FF_SCMAN" --parent "$FF_DOC" --plan-only
check "P-subchief-tracks: picks only from the sub-chief's tracks, reserves included" "ACME-211 ACME-221 ACME-212 ACME-222" "$(ff_pick_keys)"

ff_reset_state; ff_fleet 10; ff_slots 20 4; rm -f "$FF_POOL_LOG"
holder_start
before="$(ff_nrows)"
ff_run slots --doc "$FF_DOC" --workers-from "$FF_MAN"
holder_stop
has "P-slots: the station line" "$FF_OUT" "station free=10 target=40 share=34 own=20 own-free=8 ciwait=4 held=2"
has "P-slots: the sub-chief line" "$FF_OUT" "subchief sc9 k=6 occupied=4 free=2"
check "P-slots: exit 0 under a held lock" "0" "$FF_RC"
check "P-slots: no pool read" "no" "$([ -e "$FF_POOL_LOG" ] && echo yes || echo no)"
check "P-slots: no ledger row" "$before" "$(ff_nrows)"

ff_reset_state; printf 'none no-t3-cli\n' > "$WORK/slots.out"
ff_plan
has "P-no-t3: STOP no-t3" "$FF_OUT" "STOP no-t3 no-t3-cli"
check "P-no-t3: exit 3" "3" "$FF_RC"
check "P-no-t3: no PICK" "0" "$(ff_picks)"
check "P-no-t3: the done row says stopped:no-t3" "stopped:no-t3" "$(jq -s -r '.[-1].state' "$FF_LEDGER")"
printf 'none off-project bucket=b project=p\n' > "$WORK/slots.out"
ff_run slots --doc "$FF_DOC" --workers-from "$FF_MAN"
check "P-no-t3: slots prints slots none off-project" "slots none off-project" "$FF_OUT"
check "P-no-t3: slots exits 4" "4" "$FF_RC"

ff_reset_state; ff_doc_plain "subchief: big slots=41 doc=$FF_SCDOC"
ff_run slots --doc "$FF_DOC" --workers-from "$FF_MAN"
check "P-slots-unread: a sum of 41 exits 3" "3" "$FF_RC"
check "P-slots-unread: with one slots unread line" "1" "$(printf '%s\n' "$FF_OUT" | grep -c '^slots unread ')"
ff_reset_state; ff_fleet_raw "bank-preflight: FLEET native=0 t3=? mode=active total=7/50"
ff_run slots --doc "$FF_DOC" --workers-from "$FF_MAN"
check "P-slots-unread: t3=? exits 3" "3" "$FF_RC"
check "P-slots-unread: with one slots unread line" "1" "$(printf '%s\n' "$FF_OUT" | grep -c '^slots unread ')"

ff_reset_state; printf 'not json\n' > "$FF_LEDGER"
ff_plan
has "P-ledger-unread: an unparsable ledger stops" "$FF_OUT" "STOP ledger-unread"
check "P-ledger-unread: exit 3" "3" "$FF_RC"

ff_reset_state; rm -f "$FF_LEDGER"; mkdir "$FF_LEDGER"
ff_plan
has "P-ledger-unwritable: an unwritable ledger stops" "$FF_OUT" "STOP ledger-unwritable"
check "P-ledger-unwritable: exit 3" "3" "$FF_RC"
lacks "P-ledger-unwritable: no pick is printed" "$FF_OUT" "PICK "
rmdir "$FF_LEDGER"

printf '#!/usr/bin/env bash\npython3 -I "$@"\nrc=$?\nrm -f "$RO_LEDGER"\nmkdir "$RO_LEDGER"\nexit $rc\n' > "$WORK/ro-wrapper.sh"
ff_reset_state; ff_pool_write 301 302; ff_env "RO_LEDGER=$FF_LEDGER" "FLEET_FILL_PLAN_CMD=bash $WORK/ro-wrapper.sh $HERE/fill_plan.py"
ff_plan
has "P-ledger-unwritable: a failed done append stops" "$FF_OUT" "STOP ledger-unwritable"
check "P-ledger-unwritable: a failed done append exits 3 over a planned run" "3" "$FF_RC"
has "P-ledger-unwritable: the plan was made before the done append failed" "$FF_OUT" "PICK 1 "
rmdir "$FF_LEDGER"

ff_reset_state; ff_pool_write 301 302; ff_env "FF_HOLDS_RC=1"
ff_plan
has "P-holds-unread: a failing holds reader stops" "$FF_OUT" "STOP holds-unread"
check "P-holds-unread: exit 3" "3" "$FF_RC"

ff_reset_state; printf '08\n' > "$FF_CLOCK"
before_s="$(date +%s)"
ff_plan
after_s="$(date +%s)"
check "P-clock-octal: a clock offset of 08 plans" "0" "$FF_RC"
ts="$(jq -s -r '.[0].ts' "$FF_LEDGER")"
case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
check "P-clock-octal: the ledger ts is the run's real second plus eight" "yes" "$([ "$((ts - 8))" -ge "$before_s" ] && [ "$((ts - 8))" -le "$after_s" ] && echo yes || echo no)"

ff_reset_state
NOW="$(date +%s)"
printf '{"row":"running","run_id":"bbbb00000002","ts":%s,"run":"prepare","doc":"%s","pid":1}\n' "$((NOW - 1600))" "$FF_DOC" >> "$FF_LEDGER"
printf '{"row":"handed-off","run_id":"bbbb00000002","ts":%s,"run":"prepare","doc":"%s","sealed_at":%s,"picks":[{"key":"ACME-501","label":"N1","state":"reserved"}]}\n' "$((NOW - 1590))" "$FF_DOC" "$((NOW - 1500))" >> "$FF_LEDGER"
printf '{"row":"running","run_id":"cccc00000003","ts":%s,"run":"prepare","doc":"%s","pid":999999}\n' "$((NOW - 900))" "$FF_DOC" >> "$FF_LEDGER"
printf '{"row":"prepared","run_id":"cccc00000003","ts":%s,"key":"ACME-502","label":"N2","date":"2026-12-11","manifest":"%s","title_token":"cccc0000:N2"}\n' "$((NOW - 890))" "$FF_MAN" >> "$FF_LEDGER"
printf '{"threads":[{"threadId":"thr-77","title":"ACME-501-N1 slug [fill:bbbb0000:N1]","state":"running"}]}\n' > "$WORK/threads.json"
ff_env "FF_THREADS_FILE=$WORK/threads.json"
before="$(ff_nrows)"
ff_plan
has "P-reap-list: the expired handed-off run is listed" "$FF_OUT" "REAP run=bbbb00000002 handed-off"
has "P-reap-list: the dead run is listed" "$FF_OUT" "REAP run=cccc00000003 dead"
has "P-reap-list: the late thread would be named" "$FF_OUT" "LATE thr-77"
check "P-reap-list: only the new running and done rows were added" "$((before + 2))" "$(ff_nrows)"
check "P-reap-list: no run was ended" "0" "$(jq -s -r '[.[] | select(.run_id=="bbbb00000002" or .run_id=="cccc00000003") | select(.row=="done")] | length' "$FF_LEDGER")"

ff_reset_state; ff_fleet 4; ff_pool_write 301 302 303 304 305 306
ff_env "FLEET_FILL_POOL_DEADLINE=1" "FF_CEILING=100" "FF_COUNT=90"
printf '1000\n' > "$FF_CLOCK"
ff_plan
ts="$(jq -s -r '.[0].ts' "$FF_LEDGER")"
case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
has "P-deadline-formula: deadline_picks is min(slack, headroom, candidates) = 4" "$FF_OUT" "deadline_picks=4"
has "P-deadline-formula: the deadline is ts + 1 + 30 + 30 x 4" "$FF_OUT" "deadline=$((ts + 151)) "
check "P-deadline-formula: the clock seam moved ts" "yes" "$([ "$ts" -ge "$(( $(date +%s) + 900 ))" ] && echo yes || echo no)"
ff_env "FF_COUNT=98"
ff_plan
has "P-deadline-formula: headroom 2 gives deadline_picks=2" "$FF_OUT" "deadline_picks=2"

SAVE_B="$FF_B"; SAVE_DOC="$FF_DOC"; SAVE_MAN="$FF_MAN"; SAVE_HO="$FF_HO"; SAVE_MIRROR="$FF_MIRROR"; SAVE_LEDGER="$FF_LEDGER"; SAVE_LOCK="$FF_LOCK"; SAVE_REC="$FF_REC"
RW="$WORK/real"; mkdir -p "$RW/HIMMEL" "$RW/ho" "$RW/b" "$RW/git"
FF_B="$RW/b"; FF_DOC="$RW/b/chief.md"; FF_MAN="$RW/b/chief.fleet.json"; FF_HO="$RW/ho"; FF_MIRROR="$RW/HIMMEL"; FF_LEDGER="$RW/b/fill-ledger.jsonl"; FF_LOCK="$RW/b/.fleet-fill.lock"
ff_reset_state
rm -f "$FF_MIRROR"/ACME-*.md
KP=HIMMEL
mkreal() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# %s: %s\n\n## Description\n\n%s\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' "$1" "$1" "$2" "$3" > "$FF_MIRROR/$1.md"
}
mkreal $KP-31 "first sharer" "Edit scripts/lib/shared.sh."
mkreal $KP-32 "second sharer" "Edit scripts/lib/shared.sh."
mkreal $KP-33 "held by the chief" "Edit scripts/lib/s33.sh."
mkreal $KP-34 "plain" "Edit scripts/lib/s34.sh."
printf 'v1.0.1\tfalse\t\n' > "$RW/HIMMEL.versions.tsv"
git -C "$RW/git" init -q -b main
git -C "$RW/git" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
printf '#!/usr/bin/env bash\ncase "$1 $2" in "pr list") exit 0 ;; "pr view") exit 1 ;; esac\nexit 64\n' > "$RW/gh"; chmod +x "$RW/gh"
printf "const a=process.argv.slice(2);if(a[0]==='release'&&a[1]==='core-check')for(const k of a.slice(a.indexOf('--key')+1))console.log('NOT-CORE '+k);else process.exit(2);\n" > "$RW/jira.js"
ff_doc_plain "pool-disposition: $KP-33 park"
printf '{"schema":1,"workers":[]}\n' > "$FF_MAN"
rm -f "$FF_B/fleet-control.json"
FF_REC="$(env -i HOME="$FF_HOME" PATH="$PATH" HANDOVER_DIR="$FF_HO" USER_SLUG=tester bash "$HERE/priority.sh" path)"
mkdir -p "$(dirname "$FF_REC")"
mkrecord "{\"id\":\"open-track\",\"title\":\"Open\",\"waves\":[[\"$KP-31\",\"$KP-32\",\"$KP-33\",\"$KP-34\"]]}" null
ff_env "FILL_POOL_CMD=" "JIRA_PROJECT_KEY=HIMMEL" "NEXT_DISPATCH_GH_CMD=$RW/gh" "NEXT_DISPATCH_GIT_DIR=$RW/git" "NEXT_DISPATCH_MAIN_REF=main" "NEXT_DISPATCH_JIRA_CLI=$RW/jira.js" \
    "NEXT_DISPATCH_BODY_CACHE=off" "HIMMEL_CORE_CHECK_BATCH=off" "NEXT_DISPATCH_NOW=1796000000" "TICKET_STATUS_STATE_DIR=$RW/ts-none" "HIMMEL_ADMISSIONS_LEDGER=$RW/ledger-none.jsonl"
ff_plan
check "P-realwhy: the real listing's line order is the PICK order" "$KP-31 $KP-34" "$(ff_pick_keys)"
has "P-realwhy: the second sharer is SKIP collides with the first" "$FF_OUT" "SKIP $KP-32 collides $KP-31"
has "P-realwhy: the held key is SKIP parked" "$FF_OUT" "SKIP $KP-33 parked"
FF_B="$SAVE_B"; FF_DOC="$SAVE_DOC"; FF_MAN="$SAVE_MAN"; FF_HO="$SAVE_HO"; FF_MIRROR="$SAVE_MIRROR"; FF_LEDGER="$SAVE_LEDGER"; FF_LOCK="$SAVE_LOCK"; FF_REC="$SAVE_REC"

ff_reset_state
ff_run --doc "$FF_DOC" --workers-from "$FF_MAN"
check "P-prepare-gate: a run with no --plan-only exits 2" "2" "$FF_RC"
has "P-prepare-gate: the refusal says so" "$FF_OUT$FF_ERR" "prepare not built (S3)"

SHARD_RUN() { ff_run --doc "$FF_SCDOC" --workers-from "$FF_SCMAN" --parent "$FF_DOC" --plan-only; }
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=3 doc=$FF_SCDOC" "subchief: sc9 slots=3 doc=$WORK/other.md"
SHARD_RUN
has "P-shard-dup: a duplicate shard title stops" "$FF_OUT" "STOP shard-duplicate"
check "P-shard-dup: exit 3" "3" "$FF_RC"
check "P-shard-dup: nothing is picked" "0" "$(ff_picks)"
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=3 doc=$FF_SCDOC" "subchief: sc10 slots=3 doc=$FF_SCDOC"
ff_plan
has "P-shard-dup: two shards on one doc stop the parent fill too" "$FF_OUT" "STOP shard-duplicate"
ff_reset_state; ff_fleet 10; ff_slots 5 4
printf '{"schema":1,"shard":"other","workers":[]}\n' > "$FF_SCMAN"
SHARD_RUN
has "P-shard-manifest: a manifest naming another shard stops" "$FF_OUT" "STOP shard-manifest-mismatch"
check "P-shard-manifest: nothing is picked" "0" "$(ff_picks)"
ff_run --doc "$FF_SCDOC" --workers-from "$FF_MAN" --parent "$FF_DOC" --plan-only
has "P-shard-manifest: a shard fill handed the main manifest stops" "$FF_OUT" "STOP shard-manifest-mismatch"
ff_reset_state; ff_fleet 10; ff_slots 5 4
printf '{"schema":1,"shard":"other","workers":[]}\n' > "$FF_SCMAN"
ff_plan
has "P-shard-manifest: the parent fill refuses a mislabelled shard manifest" "$FF_OUT" "STOP shard-manifest-mismatch"
ff_reset_state; ff_fleet 10; ff_slots 5 4
printf '{"schema":1,"shard":"sc9","workers":[]}\n' > "$FF_SCMAN"
SHARD_RUN
check "P-shard-manifest: a matching shard id fills as before" "2" "$(ff_picks)"
ap() { printf -- '## Results\n- 10:0%s SHARD-APPROVAL shard=%s pr=%s' "$1" "$2" "$1"; }
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=6 doc=$FF_SCDOC" "$(ap 1 sc9)" "$(ap 2 sc9)"
SHARD_RUN
check "P-shard-pause: 2 untransferred approvals still fill" "2" "$(ff_picks)"
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=6 doc=$FF_SCDOC" "$(ap 1 sc9)" "$(ap 2 sc9)" "$(ap 3 sc9)"
SHARD_RUN
has "P-shard-pause: 3 untransferred approvals pause the shard's fill" "$FF_OUT" "STOP shard-paused"
check "P-shard-pause: exit 3" "3" "$FF_RC"
check "P-shard-pause: nothing is picked" "0" "$(ff_picks)"
ff_plan
check "P-shard-pause: the main chief's own fill is not paused" "0" "$(printf '%s\n' "$FF_OUT" | grep -c 'STOP shard-paused')"
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=6 doc=$FF_SCDOC" "$(ap 1 sc9)" "$(ap 2 sc9)" "$(ap 3 sc9)" "- 10:09 SHARD-APPROVAL-TAKEN shard=sc9 pr=3"
SHARD_RUN
check "P-shard-pause: a taken approval lifts the pause" "2" "$(ff_picks)"
ff_reset_state; ff_fleet 10; ff_slots 5 4
ff_doc_plain "subchief: sc9 slots=6 doc=$FF_SCDOC" "$(ap 1 sc8)" "$(ap 2 sc8)" "$(ap 3 sc8)"
SHARD_RUN
check "P-shard-pause: another shard's approvals never pause this one" "2" "$(ff_picks)"

wall=$(($(date +%s) - START_S))
printf 'INFO: wall time %d s (cap 600 s)\n' "$wall"
printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
