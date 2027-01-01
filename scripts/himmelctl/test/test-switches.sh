#!/usr/bin/env bash
# test-switches.sh — `himmelctl switches` on a made-up crontab and home; the real crontab and home are never read.
# shellcheck disable=SC2329
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HERE/../bin.js"
FAILED=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1"; FAILED=1; }
check() { local name=$1; shift; if "$@"; then pass "$name"; else fail "$name"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
lacks() { ! has "$1" "$2"; }

. "$HERE/_hermetic-home.sh"
W="$(mktemp -d "${_HPROV_BASE%/}/switches.XXXXXX")" || exit 1
trap 'rm -rf "$W" "$HIMMEL_PROVENANCE_DIR"' EXIT
export HOME="$W/home" CT="$W/tab"
unset GRAPHMAP_BAT_DIR HIMMEL_CRONTAB_LOCK CT_BROKEN
mkdir -p "$HOME/.himmel/state" "$W/bin"

cat > "$W/bin/crontab" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = -l ]; then
    [ -z "${CT_BROKEN:-}" ] || { echo "crontab: cannot open the spool" >&2; exit 1; }
    [ -f "$CT" ] || { echo "no crontab for tester" >&2; exit 1; }
    cat "$CT"
elif [ "${1:-}" = - ]; then
    cat > "$CT"
else
    exit 64
fi
STUB
chmod +x "$W/bin/crontab"
export PATH="$W/bin:$PATH"
[ "$(command -v crontab)" = "$W/bin/crontab" ] || { echo "FAIL - the made-up crontab is not the one found"; exit 1; }

PAUSED='#2520#'
reset_tab() {
    cat > "$CT" <<TAB
MAILTO=""
# a note about 5 things
17 * * * * PATH=/usr/bin bash /r/tmp-reap.sh --apply # HIMMEL-TmpReap
$PAUSED 0 6 * * * bash /r/doctor-cadence.sh run # HIMMEL-Doctor
#codemap-per-merge# 30 * * * * bash /r/vault-stall.sh # HIMMEL-VaultStall
#  5 3 * * * bash /r/drift.sh 'a  b' # HIMMEL-DriftFix
@daily /usr/bin/true	# HIMMEL-WeeklyRollup
*/5 * * * * /home/me/own-job.sh
TAB
    printf '0 1 * * * printf \047\\x\351\047 # HIMMEL-StateFeed\n\n' >> "$CT"
    cp "$CT" "$W/orig"
}

sw() { OUT="$(node "$BIN" switches "$@" 2>&1)"; RC=$?; }
json_get() {
    node "$BIN" switches --json 2>/dev/null | node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8")).find(x=>x.id===process.argv[1]);process.stdout.write(r?String(r[process.argv[2]]):"<none>")' "$1" "$2"
}
is() { [ "$(json_get "$1" "$2")" = "$3" ]; }
same() { cmp -s "$CT" "$W/orig"; }
printf '#!/usr/bin/env bash\nexec node "%s" "$@"\n' "$BIN" > "$W/bin/himmelctl"
chmod +x "$W/bin/himmelctl"
run_shown() {
    local words=${1#from your own terminal: }
    [ "$words" != "$1" ] || { fail "no command is shown: $1"; return; }
    python3 -I "$HERE/pty-run.py" 120 bash -c "$words" > "$W/shown" 2>&1 </dev/null || { fail "the shown command runs: $words"; cat "$W/shown"; }
}

reset_tab
sw
check "listing exits 0" [ "$RC" -eq 0 ]
check "a live job is on" is cron:HIMMEL-TmpReap state on
check "#2520# reads as paused" is cron:HIMMEL-Doctor state off
check "#2520# belongs to the operator" is cron:HIMMEL-Doctor owner operator
check "#codemap-per-merge# reads as paused" is cron:HIMMEL-VaultStall state off
check "plain # before a himmel job reads as paused" is cron:HIMMEL-DriftFix state off
check "listing leaves the table alone" same
check "the shown merge stop command names off.merge" has "$(json_get merge-stops back)" "/off.merge'"

sw off cron:HIMMEL-TmpReap --reason "disk work"
check "off exits 0" [ "$RC" -eq 0 ]
check "off writes the one spelling" grep -Eq '^#paused [0-9]{4}-[0-9]{2}-[0-9]{2} disk work# 17 \* \* \* \* PATH=/usr/bin bash /r/tmp-reap.sh --apply # HIMMEL-TmpReap$' "$CT"
check "off changes exactly one line" [ "$(diff "$W/orig" "$CT" | grep -c '^>')" = 1 ]
check "off reads back as off" is cron:HIMMEL-TmpReap state off
check "off reads back the reason" is cron:HIMMEL-TmpReap reason "disk work"
BAK="$(find "$HOME/.himmel/state/switches" -name 'crontab.*.bak' 2>/dev/null | head -n 1)"
check "a copy of the old table is kept" cmp -s "${BAK:-/nonexistent}" "$W/orig"
check "the copy is private" [ -n "$(find "${BAK:-/nonexistent}" -perm 600 2>/dev/null)" ]
sw on cron:HIMMEL-TmpReap
check "on exits 0" [ "$RC" -eq 0 ]
check "off then on gives identical bytes" same

sw off cron:HIMMEL-StateFeed --reason x
check "the non-UTF-8 job goes off" [ "$RC" -eq 0 ]
sw on cron:HIMMEL-StateFeed
check "and on again" [ "$RC" -eq 0 ]
check "non-UTF-8 bytes and a trailing blank line survive" same

sw on cron:HIMMEL-VaultStall
check "#codemap-per-merge# comes back on" grep -qx '30 \* \* \* \* bash /r/vault-stall.sh # HIMMEL-VaultStall' "$CT"

reset_tab
sw on cron:HIMMEL-DriftFix
check "a job that spends money needs --yes" [ "$RC" -eq 3 ]
check "without --yes nothing changes" same
sw on cron:HIMMEL-DriftFix --yes
check "plain # comes back on with --yes" grep -qx "5 3 \* \* \* bash /r/drift.sh 'a  b' # HIMMEL-DriftFix" "$CT"

reset_tab
sw on cron:HIMMEL-Doctor --yes
check "on refuses a #2520# pause" [ "$RC" -eq 3 ]
check "and prints the operator's way" has "$OUT" "crontab -e"
check "the #2520# line stays" same

OWN="$(node "$BIN" switches --json | node -e 'console.log(JSON.parse(require("fs").readFileSync(0,"utf8")).find(r=>r.id.startsWith("cron:line-")).id)')"
sw off "$OWN" --reason x
check "an untagged job goes off" [ "$RC" -eq 0 ]
sw on "$OWN" --yes
check "and on again" [ "$RC" -eq 0 ]
check "an untagged job goes off and on" same

printf '1 1 * * * a # HIMMEL-Twin\n2 2 * * * b # HIMMEL-Twin\n' > "$CT"; cp "$CT" "$W/orig"
sw off cron:HIMMEL-Twin --reason x
check "a shared name alone is not an id" [ "$RC" -eq 2 ]
check "and changes nothing" same

printf '1 1 * * * a # HIMMEL-Same\n1 1 * * * a # HIMMEL-Same\n' > "$CT"
ONE="$(node "$BIN" switches --json | node -e 'console.log(JSON.parse(require("fs").readFileSync(0,"utf8")).filter(r=>r.id.startsWith("cron:HIMMEL-Same"))[0].id)')"
sw off "$ONE" --reason x
sw off "$ONE:2" --reason x
check "two identical lines are switched one by one" [ "$(grep -c '^#paused ' "$CT")" = 2 ]

printf '6~15 * * * * a # HIMMEL-Range\n' > "$CT"
check "a randomised range is a job" is cron:HIMMEL-Range state on

reset_tab
sw off cron:HIMMEL-TmpReap
check "off without --reason exits 2" [ "$RC" -eq 2 ]
sw off cron:HIMMEL-TmpReap --reason 'a # b'
check "a reason with # exits 2" [ "$RC" -eq 2 ]
sw off cron:HIMMEL-Nope --reason x
check "an unknown id exits 2" [ "$RC" -eq 2 ]
check "none of these changed the table" same

export CT_BROKEN=1
sw off cron:HIMMEL-TmpReap --reason x
check "an unreadable crontab is refused" [ "$RC" -eq 1 ]
check "an unreadable crontab is not rewritten" same
sw
check "the listing says unreadable, not empty" has "$OUT" "unreadable"
check "and exits 1" [ "$RC" -eq 1 ]
unset CT_BROKEN
rm -f "$CT"
sw
check "no crontab at all is an empty list" [ "$RC" -eq 0 ]

reset_tab
mkdir -p "$HOME/.himmel/state/cp" "$HOME/.himmel/state/holds"
: > "$HOME/.himmel/state/cp/off.pr-1"
: > "$HOME/.himmel/state/holds/OFF"
printf '{"policy":{"guards":{"block-bare-qmd-query":"off","guard-worker-wakeup":"warn","worktree-ceiling":"warn","rogue-schedule":"enforce"},"HIMMEL_FLEET_CAP":"50"}}' > "$HOME/.himmel/config.json"
cp "$HOME/.himmel/config.json" "$W/config.orig"
check "a guard shows its set value" is guard:worktree-ceiling state warn
for id in implementor-lane-steering guard-worker-wakeup leaf-non-delegation; do
    check "a mode that no started program reads is not offered: $id" is "guard:$id" state '<none>'
done
check "every listed mode reader reads its key and is started" node -e '
const fs = require("fs"), path = require("path"), root = path.resolve(process.argv[1]);
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");
const { modeReaders } = require(path.join(root, "scripts/himmelctl/lib/switches.json"));
for (const [key, reader] of Object.entries(modeReaders)) {
  if (!read(reader.script).includes("workflow_guard_enabled " + key)) process.exit(1);
  if (!read(reader.startedBy).includes(path.basename(reader.script))) process.exit(1);
}' "$HERE/../../.."
SHARERS="agy-native-orchestration rogue-schedule agy-manage-task-input agy-subagent-registry agy-subagent-type"
for id in $SHARERS; do check "one enforced sharer shows all as on: $id" is "guard:$id" state on; done
SHARED_BACK="$(json_get guard:agy-native-orchestration back)"
check "the off command names the sharer that enforces" has "$SHARED_BACK" "policy.guards.rogue-schedule off"
check "a stored mode the check does not allow shows as on" is guard:block-bare-qmd-query state on
refusal="$(node "$HERE/../bin.js" config set policy.guards.read-clamp warn 2>&1 </dev/null)"; rc=$?
check "config set refuses warn on an enforce-only check" [ "$rc" -ne 0 ]
check "the refusal names the allowed modes" [ "${refusal#*allowedModes \[enforce\]}" != "$refusal" ]
check "a policy value is listed" is policy:HIMMEL_FLEET_CAP state 50
check "a merge stop is listed" is merge-stop:pr-1 state off
check "the holds marker is listed" is holds:write state off
check "a check with no off mode is not told to switch off" is guard:require-quiet-run back "this check only enforces; there is nothing to switch"
for id in guard:block-bare-qmd-query policy:HIMMEL_FLEET_CAP merge-stop:pr-1 holds:write ci-runner; do
    sw on "$id" --yes
    check "on refuses $id" [ "$RC" -eq 3 ]
    sw off "$id" --reason x
    check "off refuses $id" [ "$RC" -eq 3 ]
done
check "no guard value changed" cmp -s "$HOME/.himmel/config.json" "$W/config.orig"
run_shown "$SHARED_BACK"
for id in $SHARERS; do check "the shown off command switches all of them off: $id" is "guard:$id" state off; done
check "a switch that is off is offered enforce" has "$(json_get guard:agy-subagent-type back)" "policy.guards.agy-subagent-type enforce"
RAISED="$W/raised"
mkdir -p "$RAISED/scripts/lib" "$RAISED/scripts/guardrails" "$RAISED/.himmel"
for f in policy.mjs policy-home.cjs config-seam-gate.sh chokepoint-seam-guard.sh; do cp "$HERE/../../lib/$f" "$RAISED/scripts/lib/"; done
cp "$HERE/../../guardrails/guards.json" "$RAISED/scripts/guardrails/"
git init -q "$RAISED"
in_raised() { HIMMELCTL_REPO_ROOT="$RAISED" json_get "$@"; }
printf '{"policy":{"guards":{"agy-native-orchestration":"enforce"}}}' > "$HOME/.himmel/config.json"
printf 'policy.guards.rogue-schedule=enforce\n' > "$RAISED/.himmel/project.conf"
BACK="$(in_raised guard:agy-native-orchestration back)"
check "a sharer the project raises is named" has "$BACK" "policy.guards.rogue-schedule raised in $RAISED/.himmel/project.conf"
check "no command is shown that would leave the switch on" lacks "$BACK" "config set"
printf '{"policy":{"guards":{"rogue-schedule":"enforce"}}}' > "$HOME/.himmel/config.json"
BACK="$(in_raised guard:rogue-schedule back)"
check "the same value in both files names the project first" has "$BACK" "policy.guards.rogue-schedule raised in "
check "and shows no command" lacks "$BACK" "config set"
printf '{"policy":{"guards":{"agy-native-orchestration":"enforce"}}}' > "$HOME/.himmel/config.json"
rm "$RAISED/.himmel/project.conf"
BACK="$(in_raised guard:agy-native-orchestration back)"
check "without the project's raise the off command is shown" has "$BACK" "config set policy.guards.agy-native-orchestration off"
run_shown "$BACK"
for id in $SHARERS; do check "and it switches all of them off: $id" [ "$(in_raised "guard:$id" state)" = off ]; done

ACCOUNT="$W/account"
mkdir -p "$ACCOUNT/.himmel"
cat > "$W/account.cjs" <<'JS'
const os = require('node:os');
const real = os.userInfo;
os.userInfo = (...args) => ({ ...real(...args), homedir: process.env.ACCOUNT_HOME });
JS
printf '{"policy":{"guards":{"agy-native-orchestration":"enforce"}}}' > "$HOME/.himmel/config.json"
printf '{"policy":{"guards":{"rogue-schedule":"enforce"},"HIMMEL_FLEET_CAP":"7"}}' > "$ACCOUNT/.himmel/config.json"
by_account() (
    unset HIMMEL_POLICY_FOLLOWS_HOME
    export ACCOUNT_HOME="$ACCOUNT" NODE_OPTIONS="--require=$W/account.cjs"
    "$@"
)
check "with two homes the row names the account's settings" has "$(by_account json_get guard:rogue-schedule where)" "$ACCOUNT/.himmel/config.json"
check "a policy value is the account's" [ "$(by_account json_get policy:HIMMEL_FLEET_CAP state)" = 7 ]
BACK="$(by_account json_get guard:rogue-schedule back)"
check "the command comes from the same settings as the mode" [ "$BACK" = "from your own terminal: env HOME='$ACCOUNT' himmelctl config set policy.guards.rogue-schedule off" ]
by_account run_shown "$BACK"
check "and it switches the check off" [ "$(by_account json_get guard:rogue-schedule state)" = off ]

printf '{"policy":{"guards":null,"workflowGuards":{"antigravity_orchestration":true}}}' > "$HOME/.himmel/config.json"
sw
check "empty guard settings do not stop the listing" [ "$RC" -eq 0 ]
for id in $SHARERS; do check "the older setting shows as on: $id" is "guard:$id" state on; done
run_shown "$(json_get guard:agy-native-orchestration back)"
for id in $SHARERS; do check "and the shown command switches it off: $id" is "guard:$id" state off; done
mkdir -p "$W/station"
printf '{}' > "$HOME/.himmel/config.json"
printf '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}' > "$W/station/config.json"
by_station() ( export HIMMEL_CONFIG_DIR="$W/station" HIMMEL_LUNA_CONFIG_PATH="$W/station/config.json"; "$@"; )
check "the older setting in the station's own folder shows as on" [ "$(by_station json_get guard:worktree-ceiling state)" = on ]
by_station run_shown "$(by_station json_get guard:worktree-ceiling back)"
check "and the shown command switches it off there" [ "$(by_station json_get guard:worktree-ceiling state)" = off ]
printf '{}' > "$HOME/.himmel/config.json"
mkdir -p "$W/nojq"
for tool in bash node git grep env dirname cat; do ln -s "$(command -v "$tool")" "$W/nojq/$tool"; done
check "without jq the list shows what the check itself reads" [ "$(PATH="$W/bin:$W/nojq" ACCOUNT_HOME="$HOME" NODE_OPTIONS="--require=$W/account.cjs" by_station json_get guard:worktree-ceiling state)" = off ]
mkdir -p "$W/nobash"
for tool in node git env; do ln -s "$(command -v "$tool")" "$W/nobash/$tool"; done
ALT="$(command -v bash)"
printf '#!%s\nPATH=%q exec %q "$@"\n' "$ALT" "$PATH" "$ALT" > "$W/alt-bash"; chmod +x "$W/alt-bash"
NODE="$(command -v node)"
OUT="$(HIMMELCTL_BASH="$W/alt-bash" HIMMEL_CONFIG_DIR="$W/station" PATH="$W/nobash" \
    ACCOUNT_HOME="$HOME" NODE_OPTIONS="--require=$W/account.cjs" "$NODE" "$BIN" switches --json 2>/dev/null \
    | "$NODE" -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0,"utf8")).find((r)=>r.id==="guard:worktree-ceiling").state)')"
check "the bash named in HIMMELCTL_BASH reads the older setting" [ "$OUT" = on ]
rm "$W/station/config.json"; mkfifo "$W/station/config.json"
OUT="$(HIMMEL_CONFIG_DIR="$W/station" timeout 60 node "$BIN" switches 2>&1)"; RC=$?
check "a station setting that is no regular file does not stop the listing" [ "$RC" -eq 0 ]
rm "$HOME/.himmel/config.json"; mkfifo "$HOME/.himmel/config.json"
OUT="$(timeout 60 node "$BIN" switches 2>&1)"; RC=$?
check "account settings that are no regular file do not stop the listing" [ "$RC" -eq 0 ]
check "and they show as unreadable" has "$OUT" unreadable
check "with a way to look that does not wait on the pipe" has "$OUT" "this is no regular file; look at it: ls -l"
rm "$HOME/.himmel/config.json"
printf '{"policy":{"guards":{"worktree-ceiling":"off"},"workflowGuards":[]}}' > "$HOME/.himmel/config.json"
check "settings that cannot be read leave the check on" is guard:worktree-ceiling state on
check "and its way back names the command that shows why" has "$(json_get guard:worktree-ceiling back)" "could not be read, so this check enforces; see what is wrong: himmelctl config list policy"
check "the merge stop stays" [ -e "$HOME/.himmel/state/cp/off.pr-1" ]
check "no runner stop file appeared" [ ! -e "$HOME/.himmel/ci-runner.stop" ]
STOP="$HERE/../../handover/stop.sh"
T3_THREAD_ID=other-chief bash "$STOP" pr 8 "made-up reason" >/dev/null
check "a stop set with stop.sh is listed" is merge-stop:pr-8 state off
BACK="$(json_get merge-stop:pr-8 back)"
check "its way back is stop.sh, not rm" has "$BACK" "stop.sh' off pr 8"
T3_THREAD_ID='' bash -c "$BACK" >/dev/null 2>&1
check "pasted by somebody else it lifts nothing" [ -e "$HOME/.himmel/state/cp/off.pr-8" ]
KL="$W/kitless"
mkdir -p "$KL/scripts/handover" "$KL/scripts/lib" "$KL/scripts/guardrails"
cp "$STOP" "$KL/scripts/handover/"
cp "$HERE/../../lib/prim.sh" "$HERE/../../lib/git-clean.sh" "$KL/scripts/lib/"
cp "$HERE/../../guardrails/guards.json" "$KL/scripts/guardrails/"
git init -q "$KL"
check "the copy has no chief-kit folder" [ ! -e "$KL/scripts/handover/chief-kit" ]
T3_THREAD_ID=other-chief bash "$KL/scripts/handover/stop.sh" pr 9 "made-up reason" >/dev/null
BACK="$(HIMMELCTL_REPO_ROOT="$KL" json_get merge-stop:pr-9 back)"
check "with chief-kit absent the way back names scripts/handover/stop.sh" has "$BACK" "$KL/scripts/handover/stop.sh' off pr 9"
LIFT="$(T3_THREAD_ID=other-chief bash -c "$BACK" 2>&1)"
check "pasted by its setter it lifts the stop" [ ! -e "$HOME/.himmel/state/cp/off.pr-9" ]
check "with no missing-file line" lacks "$LIFT" "No such file"
: > "$HOME/.himmel/state/cp/off.line-pass"
check "the line pass switch is no merge stop" is merge-stop:line-pass state '<none>'
check "the line pass switch has its own row" is line-pass state off
: > "$HOME/.himmel/state/cp/off.wake-threads"
check "the thread wake switch is no merge stop" is merge-stop:wake-threads state '<none>'
check "the thread wake switch has its own row" is wake-threads state off

export HOME="$W/home with space"
mkdir -p "$HOME/.himmel/state/cp"
: > "$HOME/.himmel/state/cp/off.pr-2"
check "the stop is there first" [ -e "$HOME/.himmel/state/cp/off.pr-2" ]
BACK="$(json_get merge-stop:pr-2 back)"
check "a command is shown for it" has "$BACK" "off.pr-2"
bash -c "$BACK"
check "the shown command works in a home with a space" [ ! -e "$HOME/.himmel/state/cp/off.pr-2" ]

[ "$FAILED" -eq 0 ] && echo "PASS: test-switches" || echo "FAIL: test-switches"
exit "$FAILED"
