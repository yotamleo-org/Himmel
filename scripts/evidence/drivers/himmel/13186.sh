#!/usr/bin/env bash
# evidence: with the script each one tests slowed by a few seconds, the late-pool, relay-batch, nolive and API-lane timing cases still pass because they wait for an event, and each case still goes red when the behaviour it checks is broken.
# verify: fix
# mutate: scripts/handover/chief-kit/test-tick-nolive.sh::wait_event() {
# not-shown: a real busy CI runner, replaced here by a sleep added to a scratch copy of each script, and the cases of the four suites that are not timing cases, which the suites themselves cover (https://www.gnu.org/software/bash/manual/bash.html)
# billed-exempt: hermetic evidence driver; the API-lane cases call a stub claude with a dummy key, so no billed call is made
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "EVIDENCE-SETUP $1"; exit 2; }

cd "${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}" || setup "no checkout"
root="$PWD"
work="$(mktemp -d "${TMPDIR:?}/ev-13186.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
real_node="$(command -v node)" || setup "no node"

kit=scripts/handover/chief-kit
mkdir -p "$work/bin" || setup "scratch folders"
cat > "$work/home.cjs" <<'EOF'
const os = require('node:os');
const real = os.userInfo;
os.userInfo = (...args) => ({ ...real(...args), homedir: process.env.EV_DISK_HOME });
require('node:module').syncBuiltinESMExports();
EOF
export EV_DISK_HOME="$HOME"
cat > "$work/bin/node" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --test ]; then
    shift
    case "\$*" in
        *judge-call.test.mjs | *bulk-call.test.mjs) set -- --require "$work/home.cjs" --test --test-reporter=tap --test-name-pattern="a timed-out call is TIMEOUT" "\$@" ;;
        *) exit 0 ;;
    esac
fi
exec "$real_node" "\$@"
EOF
chmod +x "$work/bin/node"

tree_of_timing_cases() {
    local t="$work/$1" f
    { mkdir -p "$t" && cp -R "$root/scripts" "$t/scripts"; } || setup "copy $1"
    f="$t/$kit/test-tick-nolive.sh"
    awk '/^old=/ { skip = 1 } /^STUB=/ { skip = 0 } !skip { print }' "$f" > "$f.cut" && mv "$f.cut" "$f"
    f="$t/$kit/test-relay-batch.sh"
    awk '{ print } /^check "a fallback SendMessage follows the bus sends"/ { print "exit $((fails > 0))"; exit }' "$f" > "$f.cut" && mv "$f.cut" "$f"
    f="$t/$kit/test-tick-fields-late-pool.sh"
    awk '/^pd_out=/ { skip = 1 } /^(export TICK_DEADLINE_SEC|PD=)/ { skip = 0 } /^PDI="/ { skip = 1 } /^if \[ -n "\$_TIMEOUT_BIN" \]/ { skip = 0 }
        !skip { print } /the next tick counts from the finished snapshot/ { print "fi\nexit $((fails > 0))"; exit }' "$f" > "$f.cut" && mv "$f.cut" "$f"
}
replace_once() {
    [ "$(grep -cF -- "$2" "$1")" = 1 ] || setup "${1##*/} no longer has one line with: $2"
    OLD="$2" NEW="$3" awk '{ i = index($0, ENVIRON["OLD"]); if (i) $0 = substr($0, 1, i - 1) ENVIRON["NEW"] substr($0, i + length(ENVIRON["OLD"])); print }' "$1" > "$1.new" && mv "$1.new" "$1"
}
start_late() {
    { LATE="$2" awk '{ print } NR == 1 { print ENVIRON["LATE"] }' "$1" > "$1.new" && mv "$1.new" "$1"; } || setup "cannot slow ${1##*/}"
}

run() {
    (cd "$work/$1" && PATH="$work/bin:$PATH" timeout 200 bash "$3") > "$work/$1.$2.out" 2>&1
    echo "$?" > "$work/$1.$2.rc"
}
run_all() {
    run "$1" late-pool "$kit/test-tick-fields-late-pool.sh" &
    run "$1" relay-batch "$kit/test-relay-batch.sh" &
    run "$1" nolive "$kit/test-tick-nolive.sh" &
    run "$1" api-lane scripts/api-lane/test-claude-api.sh &
    wait
}
rc() { cat "$work/$1.$2.rc" 2>/dev/null; }
reds() { grep -E '^(FAIL|not ok)' "$work/$1.$2.out" | cut -c1-150 | sed 's/^/      /'; }

tree_of_timing_cases slow
# shellcheck disable=SC2016 # the added lines expand in the scratch copies
{
    start_late "$work/slow/$kit/tick.sh" '[ "${TICK_POOL_WAIT:-}" != 1 ] || sleep 7'
    start_late "$work/slow/$kit/relay-batch.sh" '[ "${RELAY_BATCH_BUS_TIMEOUT:-}" != 2 ] || sleep 4'
    start_late "$work/slow/$kit/chief-wait.sh" 'sleep 5'
    start_late "$work/slow/scripts/api-lane/claude-api.sh" '[ "${QMD_KILL_GRACE_SECS:-}" != 1 ] || sleep 3'
}
echo "1. each script under test starts 3 to 7 s late, as on a busy runner"
run_all slow
bad=""
for n in late-pool relay-batch nolive api-lane; do
    echo "   $n: exit $(rc slow "$n")"
    [ "$(rc slow "$n")" = 0 ] || { bad="$bad $n"; reds slow "$n"; }
done
[ -z "$bad" ] || fail "a slow runner alone turns these red:$bad"
[ "$(grep -c '^ok .*a timed-out call is TIMEOUT' "$work/slow.api-lane.out")" = 2 ] || fail "the two timed-out-call cases did not run"

tree_of_timing_cases broken
# shellcheck disable=SC2016 # the replaced text is source code, not an expansion
{
    replace_once "$work/broken/$kit/tick.sh" 'pd_wait="${TICK_POOL_WAIT:-10}"' 'pd_wait=10'
    replace_once "$work/broken/$kit/relay-batch.sh" ') > "$dir/$i" &' ') > "$dir/$i"'
    replace_once "$work/broken/$kit/chief-wait.sh" 'key="$key$f=$v|"' '[ "$f" = workers ] || key="$key$f=$v|"'
    replace_once "$work/broken/scripts/api-lane/claude-api.sh" 'settle_dead() {' 'settle_dead() { return 0'
}
for f in "$kit/test-relay-batch.sh" "$kit/test-tick-nolive.sh" scripts/api-lane/test-claude-api.sh; do
    sed -e 's/-lt 1200 \]/-lt 100 ]/' -e 's/-lt 600 \]/-lt 50 ]/' "$work/broken/$f" > "$work/f" && cat "$work/f" > "$work/broken/$f"
done
echo "2. the checked behaviour broken, with the hang ceilings cut to 5 to 10 s:"
echo "   the tick ignores TICK_POOL_WAIT, the bus sends run in turn,"
echo "   the waiter ignores workers=, a stopped call is not settled"
run_all broken
for n in late-pool relay-batch nolive api-lane; do
    echo "   $n: exit $(rc broken "$n")"
    reds broken "$n"
done
red() { [ "$(grep -E '^(FAIL|not ok)' "$work/broken.$1.out" | grep -cF -- "$2")" -ge "${3:-1}" ] || fail "$1 stayed green on: $2"; }
red late-pool 'polled a running snapshot'
red relay-batch 'all in flight before the 2 s deadline starts'
red nolive 'waiter did not wake'
red api-lane 'its reservation is settled in the ledger' 2
echo "EVIDENCE-CLAIM holds"
