#!/usr/bin/env bash
# evidence: vm-maintain.sh openrouter points a test VM's codex at OpenRouter and stores the key through ssh stdin only, and the login probe then reads codex as live; a VM with no key is told to run that station command
# verify: fix
# mutate: scripts/vm/vm-maintain.sh::guest_out openrouter-config "echo $b64 | base64 -d | python3 -I - '$OR_MODEL' # OR-CONFIG"
set -u
# not-shown: a real VM, real ssh, the real secrets resolver, a real OpenRouter key or a model call (https://openrouter.ai/docs)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

ROOT="${EVIDENCE_REPO:-.}"
cd "$ROOT" || fail "no checkout"
script="scripts/vm/vm-maintain.sh"
[ -f "$script" ] || fail "no vm-maintain.sh in the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-13006.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/guestbin" "$w/guest/.codex" "$w/state" "$w/lock" "$w/alerts" || setup "no stub dirs"
log="$w/calls.log"; : >"$log"
fixture="fixture-or-value-$$"

cat >"$w/bin/guest-exec" <<'STUB'
#!/usr/bin/env bash
echo "guest $*" >>"$LOG"
all="$*"; cmd="${all#*-- }"
case "$cmd" in *PROBE-CREDS*|*OR-CONFIG*) HOME="$FAKE_HOME" bash -c "$cmd"; exit $? ;; esac
exit 0
STUB
cat >"$w/bin/vmsdk" <<'STUB'
#!/usr/bin/env bash
echo "sdk $*" >>"$LOG"
STUB
cat >"$w/bin/sender" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$SENT"
STUB
cat >"$w/bin/secrets" <<'STUB'
#!/usr/bin/env bash
echo "secrets $*" >>"$LOG"
name=""
while [ "$1" != "--" ]; do case "$1" in --keys) name="$2"; shift 2 ;; *) shift ;; esac; done
shift
export "$name=$FIXTURE"
exec "$@"
STUB
cat >"$w/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ssh $*" >>"$LOG"
HOME="$FAKE_HOME" PATH="$GUESTBIN:$PATH" bash -c "${!#}"
STUB
cat >"$w/guestbin/codex" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "login --with-api-key" ] || exit 2
IFS= read -r k || [ -n "$k" ]
[ -n "$k" ] || exit 1
printf '{"auth_mode":"apikey","OPENAI_API_KEY":"%s"}' "$k" >"$HOME/.codex/auth.json"
STUB
chmod +x "$w"/bin/* "$w/guestbin/codex"
printf 'approval_policy = "never"\n' >"$w/guest/.codex/config.toml"

vm() {
    env LOG="$log" FAKE_HOME="$w/guest" GUESTBIN="$w/guestbin" FIXTURE="$fixture" SENT="$w/sent" \
        VM_MAINTAIN_GUEST_EXEC="$w/bin/guest-exec" VM_MAINTAIN_VMSDK="$w/bin/vmsdk" VM_MAINTAIN_VBOX=/bin/true \
        VM_MAINTAIN_SSH="$w/bin/ssh" VM_MAINTAIN_SECRETS="$w/bin/secrets" VM_MAINTAIN_STATE_DIR="$w/state" \
        HIMMEL_VM_LOCK_DIR="$w/lock" CADENCE_ALERT_FILE="$w/alerts/log" CADENCE_ALERT_DEDUPE_DIR="$w/alerts/sent" \
        CADENCE_ALERT_SEND_CMD="$w/bin/sender" CADENCE_ALERT_SEND_FAILED_MARK="$w/alerts/mark" \
        bash "$script" "$@" 2>&1
}

echo "\$ vm-maintain.sh probe testvm   # codex has no login yet"
out="$(vm probe testvm)"; rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 1 ] || fail "the probe of a VM with no codex login exited $rc, not 1"
grep -qF "on the station run: bash scripts/vm/vm-maintain.sh openrouter testvm" <<<"$out" \
    || fail "a dead codex login still points at the expiring device sign-in, not the OpenRouter switch"

echo
echo "\$ vm-maintain.sh openrouter testvm"
out="$(vm openrouter testvm)"; rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || fail "openrouter exited $rc"

echo
echo "\$ cat ~/.codex/config.toml   # on the guest"
cat "$w/guest/.codex/config.toml"
python3 -I - "$w/guest/.codex/config.toml" <<'PY' || fail "the guest codex config does not select OpenRouter with the stored key"
import sys, tomllib
c = tomllib.load(open(sys.argv[1], "rb"))
p = c["model_providers"]["openrouter"]
assert c["model_provider"] == "openrouter" and c["approval_policy"] == "never"
assert p["base_url"] == "https://openrouter.ai/api/v1" and p["requires_openai_auth"] is True
PY
grep -qF "\"OPENAI_API_KEY\":\"$fixture\"" "$w/guest/.codex/auth.json" || fail "codex on the guest did not store the key"
echo "guest auth.json: auth_mode apikey, key stored"
! grep -qF "$fixture" "$log" || fail "the key value is on a command line or in the call log"
! grep -rqF "$fixture" "$w/state" "$w/alerts" || fail "the key value reached a state or alert file"
! grep -qF "$fixture" <<<"$out" || fail "the key value reached the output"
echo "key value on argv, call log, state, alerts or output: none"

echo
echo "\$ vm-maintain.sh probe testvm   # this fixture guest has no claude login"
out="$(vm probe testvm)"
printf '%s\n' "$out"
! grep -q "codex login EXPIRED" <<<"$out" || fail "the probe after the switch still reports codex expired"
grep -qx "PROBE codex live " "$w/state/probe-testvm.log" || fail "the probe log has no live codex line"
echo "probe log: $(grep '^PROBE codex' "$w/state/probe-testvm.log")"
echo "EVIDENCE-CLAIM holds"
