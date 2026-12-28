#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-headed-arm.sh
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/headed-arm.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
TEMPLATE="$REPO_ROOT/docs/handover/signer-template.md"

unset DRY_LAUNCHER HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_LAUNCHER_ENV_LINES HEADED_ARM_RECORDER \
    HEADED_ARM_ALLOW_TICKET_DUP HEADED_ARM_HEADLESS CHIEF_CONTEXT SIGNER_PLUGIN_ROOT HIMMEL_INSTALLED_PLUGINS_JSON \
    HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC HIMMEL_HOLD_LABEL WRITE_HOLD_OK HIMMEL_WORKER_SESSION_TABS HEADED_ARM_HOLDS_PY \
    HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_BRIDGE_SESSION HIMMEL_CONSOLE_NAME \
    HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CHIEF_PREDECESSOR 2>/dev/null || true
export UNGUARDED_LAUNCH_OK=1
export HEADED_ARM_UNAME=Linux

tmp="$(mktemp -d "${TMPDIR:-$HOME}/headed-arm-signer.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
export HIMMELCTL_CACHE_DIR="$tmp/cache"
export HOME="$tmp/home"
mkdir -p "$HOME" "$tmp/repo"
# shellcheck source=../lib/host-caps.sh
. "$HERE/../lib/host-caps.sh"
if ! host_modes_stick; then
    host_skip "headed-arm.sh's claim-lock root needs a chmod/mkdir -m 0700 that sticks; this host's modes do not"
    exit 0
fi

fails=0
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grepq "$2" -F -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() {
    local _rc=0
    grepq "$2" -F -e "$3" || _rc=$?
    case "$_rc" in
        0) echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)) ;;
        1) echo "ok - $1" ;;
        *) echo "FAIL - $1: grep itself failed (rc $_rc)"; fails=$((fails+1)) ;;
    esac
}

PAST=$(( $(date +%s) - 100 ))
NINE="HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_BRIDGE_SESSION HIMMEL_CONSOLE HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CHIEF_PREDECESSOR HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_NAME"
FOUR="HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_BRIDGE_SESSION"

mk_plugin() {
    mkdir -p "$1/hooks"
    if [ "$2" = 1 ]; then echo 'HIMMEL_SIGNER=1' > "$1/hooks/guard-rm-writes.sh"; else echo '# mode 2 only' > "$1/hooks/guard-rm-writes.sh"; fi
    if [ "$3" = 1 ]; then echo '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "hooks/guard-rm-writes.sh"}]}]}}' > "$1/hooks/hooks.json"; else echo '{}' > "$1/hooks/hooks.json"; fi
}
mk_plugin "$tmp/plug-ok" 1 1
mk_plugin "$tmp/plug-lag" 0 1
mk_plugin "$tmp/plug-nowire" 1 0
mk_plugin "$tmp/plug-comment" 0 1
echo '# HIMMEL_SIGNER is only named in this comment' > "$tmp/plug-comment/hooks/guard-rm-writes.sh"
mk_plugin "$tmp/plug-top" 1 0
echo '{"command": "hooks/guard-rm-writes.sh"}' > "$tmp/plug-top/hooks/hooks.json"
mk_plugin "$tmp/plug-mention" 1 0
for _f in plug-ok plug-lag plug-nowire plug-comment plug-top plug-mention; do
    [ -f "$tmp/$_f/hooks/guard-rm-writes.sh" ] && [ -f "$tmp/$_f/hooks/hooks.json" ] || { echo "FAIL - fixture $_f was not written"; exit 1; }
done
echo '{"note": "guard-rm-writes.sh is not registered here"}' > "$tmp/plug-mention/hooks/hooks.json"

mk_doc() {
    sed -e 's/{{KEY}}/PROJ-9001/g;s/{{RELEASE}}/v9.9.9/g;s#{{SPEC}}#/b/spec.md#g;s#{{PLAN}}#/b/plan.md#g' \
        -e 's#{{SPEC_RETURN}}#/b/sr.md#g;s#{{PLAN_RETURN}}#/b/pr.md#g;s/{{LOCK_TOKEN}}/lock-tok-77/g;s/{{[A-Z_]*}}/x/g' "$TEMPLATE" > "$1"
    [ -z "${2:-}" ] || { grep -v "^sign-$2:" "$1" > "$1.cut" && mv "$1.cut" "$1"; }
}
mk_doc "$tmp/doc.md"
mkdir -p "$tmp/stubs"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/stubs/konsole"
cp "$tmp/stubs/konsole" "$tmp/stubs/pgrep"
chmod 755 "$tmp/stubs/konsole" "$tmp/stubs/pgrep"

dry() {
    HEADED_ARM_LAUNCHER="${DRY_LAUNCHER:-claude}" SIGNER_PLUGIN_ROOT="$1" JIRA_PROJECT_KEY=HIMMEL HANDOVER_DIR="$tmp/hd" \
        HEADED_ARM_REPO="$tmp/repo" HEADED_ARM_LOCK_DIR="$tmp/dlocks" KONSOLE_CMD="$tmp/stubs/konsole" PGREP_CMD="$tmp/stubs/pgrep" \
        bash "$SCRIPT" --dry-run --role signer HIMMEL-sgn-dry "$2" "$tmp/sig-never" "$PAST" "$tmp/dlog" 2>&1
}

out="$(dry "$tmp/plug-ok" "$tmp/doc.md")"; rc=$?
check "T1 dry run: exit 0" "$rc" "0"
out_empty="$(HEADED_ARM_LAUNCHER=claude SIGNER_PLUGIN_ROOT="$tmp/plug-ok" HEADED_ARM_REPO="$tmp/repo" HEADED_ARM_LOCK_DIR="$tmp/dlocks" KONSOLE_CMD="$tmp/stubs/konsole" PGREP_CMD="$tmp/stubs/pgrep" \
    bash "$SCRIPT" --dry-run --role signer HIMMEL-sgn-dry "$tmp/doc.md" "$tmp/sig-never" "$PAST" "$tmp/dlog" '' 2>&1)"
sonnet_id="$(jq -r '.alias.sonnet // empty' "$REPO_ROOT/scripts/lanes/routing-table.json")"
contains "T1 an empty model argument still selects the table's Sonnet" "$out_empty" "--model ${sonnet_id:-none-in-the-table} "
contains "T1 argv: the signer profile's --settings" "$out" "signer.json"
contains "T1 argv: --strict-mcp-config" "$out" "--strict-mcp-config"
contains "T1 argv: --disallowedTools Edit Agent" "$out" "--disallowedTools Edit Agent"
contains "T1 argv: --permission-mode auto" "$out" "--permission-mode auto"
contains "T1 argv: the table's Sonnet by default" "$out" "--model ${sonnet_id:-none-in-the-table} "
contains "T1 argv: standard context, autocompact 200000" "$out" "--autocompact 200000"
not_contains "T1 argv: no chief --remote-control" "$out" "--remote-control"
not_contains "T1 argv: no chief brief appended" "$out" "--append-system-prompt-file"
mcp="$(grep -o -- '--mcp-config [^ ]*' <<< "$out" | head -1 | cut -d' ' -f2)"
check "T1 argv: the MCP allowlist is an empty server list" "$(jq -c '.mcpServers | keys' "$mcp" 2>/dev/null)" "[]"
envline="$(grep '^headed-arm: env ' <<< "$out")"
prefix="${envline%%CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=*} "
for n in $NINE; do
    case "$prefix" in *" -u $n "*) echo "ok - T1 env: -u $n ahead of every assignment" ;; *) echo "FAIL - T1 env: -u $n ahead of every assignment"; fails=$((fails+1)) ;; esac
done
for kv in HIMMEL_SIGNER=1 HIMMEL_SIGN_KEY=PROJ-9001 HIMMEL_SIGN_RELEASE=v9.9.9 HIMMEL_SIGN_SPEC=/b/spec.md HIMMEL_SIGN_PLAN=/b/plan.md \
    HIMMEL_SIGN_SPEC_RETURN=/b/sr.md HIMMEL_SIGN_PLAN_RETURN=/b/pr.md "HIMMEL_SIGNER_DOC=$tmp/doc.md" CLAUDE_CODE_EFFORT_LEVEL=medium \
    WORKER_SESSION_JIRA_STATUS=0 JIRA_PROJECT_KEY=HIMMEL "HANDOVER_DIR=$tmp/hd"; do
    contains "T1 env: $kv" "$envline" " $kv"
done
not_contains "T1 env: the lock token stays in the doc, never exported" "$envline" "lock-tok-77"
not_contains "T1 env: no HIMMEL_SIGN_LOCK_TOKEN" "$envline" "HIMMEL_SIGN_LOCK_TOKEN"
not_contains "T1 env: no chief marker assigned" "$envline" "HIMMEL_CONSOLE=1"

fence_src="$REPO_ROOT/scripts/jira/src/release/fence-ancestry.ts"
fence_names="$(grep -E '^export const FENCE_MARKERS' "$fence_src" | grep -oE 'HIMMEL_[A-Z_]+')"
check "T1 FENCE_MARKERS: parsed three names" "$(wc -w <<< "$fence_names" | tr -d ' ')" "3"
for n in $fence_names; do
    case "$prefix" in *" -u $n "*) echo "ok - T1 FENCE_MARKERS: $n is scrubbed" ;; *) echo "FAIL - T1 FENCE_MARKERS: $n is scrubbed"; fails=$((fails+1)) ;; esac
done

hdr_names="$(grep -oE '^sign-[a-z-]+:' "$TEMPLATE" | tr -d ':')"
probe_ln="$(grep -n -F '{{PROBE_STEP}}' "$TEMPLATE" | cut -d: -f1)"
step1_ln="$(grep -n '^1\. ' "$TEMPLATE" | head -1 | cut -d: -f1)"
step2_ln="$(grep -n '^2\. ' "$TEMPLATE" | head -1 | cut -d: -f1)"
[ -n "$probe_ln" ] && [ -n "$step1_ln" ] && [ -n "$step2_ln" ] && [ "$probe_ln" -gt "$step1_ln" ] && [ "$probe_ln" -lt "$step2_ln" ] \
    && echo "ok - T1 template: {{PROBE_STEP}} sits between step 1 and step 2" \
    || { echo "FAIL - T1 template: {{PROBE_STEP}} sits between step 1 and step 2 (probe=$probe_ln step1=$step1_ln step2=$step2_ln)"; fails=$((fails+1)); }
check "T1 header: the template has seven sign-* lines" "$(wc -w <<< "$hdr_names" | tr -d ' ')" "7"
for h in $hdr_names; do
    [ "$h" = sign-lock-token ] && continue
    mapped="HIMMEL_$(printf '%s' "$h" | tr '[:lower:]-' '[:upper:]_')"
    contains "T1 header: $h arrives as $mapped" "$envline" " $mapped="
done

mk_arm_stub() {
    local d="$1" name="$2"
    mkdir -p "$d/proc/9001"
    echo claude > "$d/proc/9001/comm"
    printf 'claude\0--model\0m\0-n\0%s\0load doc and continue\0' "$name" > "$d/proc/9001/cmdline"
    cat > "$d/claude" <<'EOF'
#!/usr/bin/env bash
command -p env > "$(dirname "$0")/child-env"
EOF
    cat > "$d/konsole" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >> "$d/record"
[ ! -f "$d/stub-env" ] || export "$(cat "$d/stub-env")"
while [ "$#" -gt 0 ] && [ "$1" != "-e" ]; do shift; done
shift
"$@" >> "$d/stub-out" 2>&1
: > "$d/confirmable"
sleep 3
EOF
    cat > "$d/pgrep" <<EOF
#!/usr/bin/env bash
if [ -e "$d/confirmable" ]; then echo 9001; exit 0; fi
exit 1
EOF
    cat > "$d/qdbus" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$(dirname "$0")/qdbus-calls"
EOF
    cat > "$d/holds.py" <<'EOF'
import sys
open(__file__ + ".called", "a").write(" ".join(sys.argv[1:]) + "\n")
EOF
    chmod 755 "$d/claude" "$d/konsole" "$d/pgrep" "$d/qdbus"
}
arm() {
    local d="$1" name="$2"; shift 2
    ( for kv in "$@"; do export "${kv?}"; done
      export KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$tmp/repo" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
          HEADED_ARM_LAUNCHER="$d/claude" HEADED_ARM_QDBUS="$d/qdbus" HEADED_ARM_HOLDS_PY="$d/holds.py" SIGNER_PLUGIN_ROOT="$tmp/plug-ok" \
          JIRA_PROJECT_KEY=HIMMEL HANDOVER_DIR="$tmp/hd"
      bash "$SCRIPT" --role signer "$name" "$tmp/doc.md" "$d/signal-never" "$PAST" "$d/log" ) > "$d/arm-out" 2>&1
}
wait_child() { local n=0; while [ "$n" -lt 80 ]; do [ -s "$1/child-env" ] && return 0; sleep 0.05; n=$((n+1)); done; return 1; }
child_has() { grep -q -E "^$2=" "$1/child-env"; }

assert_child_clean() {
    local label="$1" d="$2" bad=""
    [ -s "$d/child-env" ] || { echo "FAIL - $label: the child never ran, so its env proves nothing"; fails=$((fails+1)); return 0; }
    for n in $FOUR; do child_has "$d" "$n" && bad="$bad $n"; done
    [ -z "$bad" ] && echo "ok - $label: the child env has none of the four markers" || { echo "FAIL - $label: the child env carries:$bad"; fails=$((fails+1)); }
}

d="$tmp/arm-plain"; mk_arm_stub "$d" sgn-plain
arm "$d" sgn-plain; rc=$?
wait_child "$d" || true
check "T1 arm (plain): exit 0" "$rc" "0"
[ -s "$d/child-env" ] && echo "ok - T1 arm (plain): the child ran (positive control)" || { echo "FAIL - T1 arm (plain): the child ran (positive control)"; fails=$((fails+1)); }
for kv in HIMMEL_SIGNER=1 HIMMEL_SIGN_KEY=PROJ-9001 HIMMEL_SIGN_RELEASE=v9.9.9 HIMMEL_SIGN_SPEC=/b/spec.md HIMMEL_SIGN_PLAN=/b/plan.md \
    HIMMEL_SIGN_SPEC_RETURN=/b/sr.md HIMMEL_SIGN_PLAN_RETURN=/b/pr.md; do
    grep -q -x -F "$kv" "$d/child-env" && echo "ok - T1 arm (plain): the child carries $kv" || { echo "FAIL - T1 arm (plain): the child carries $kv"; fails=$((fails+1)); }
done

for m in $FOUR; do
    d="$tmp/arm-sh-$m"; mk_arm_stub "$d" "sgn-sh-$m"
    arm "$d" "sgn-sh-$m" "$m=1"; wait_child "$d" || true
    assert_child_clean "T1 channel shell $m" "$d"
    d="$tmp/arm-le-$m"; mk_arm_stub "$d" "sgn-le-$m"
    arm "$d" "sgn-le-$m" "HEADED_ARM_LAUNCHER_ENV=$m=1"; wait_child "$d" || true
    assert_child_clean "T1 channel launcher-env $m" "$d"
    d="$tmp/arm-ln-$m"; mk_arm_stub "$d" "sgn-ln-$m"
    arm "$d" "sgn-ln-$m" "HEADED_ARM_LAUNCHER_ENV_LINES=$m=1"; wait_child "$d" || true
    assert_child_clean "T1 channel launcher-env-lines $m" "$d"
    d="$tmp/arm-ks-$m"; mk_arm_stub "$d" "sgn-ks-$m"; echo "$m=1" > "$d/stub-env"
    arm "$d" "sgn-ks-$m"; wait_child "$d" || true
    assert_child_clean "T1 channel konsole-env $m" "$d"
done

d="$tmp/arm-ovr"; mk_arm_stub "$d" sgn-ovr
arm "$d" sgn-ovr "HEADED_ARM_LAUNCHER_ENV=HIMMEL_SIGNER=0 HIMMEL_SIGN_KEY=OTHER-1"; rc=$?; wait_child "$d" || true
check "T1 launcher-env override: exit 0" "$rc" "0"
grep -q '^HIMMEL_SIGNER=1$' "$d/child-env" && echo "ok - T1 launcher-env override: HIMMEL_SIGNER stays 1" || { echo "FAIL - T1 launcher-env override: HIMMEL_SIGNER stays 1"; fails=$((fails+1)); }
grep -q '^HIMMEL_SIGN_KEY=PROJ-9001$' "$d/child-env" && echo "ok - T1 launcher-env override: HIMMEL_SIGN_KEY stays the doc's" || { echo "FAIL - T1 launcher-env override: HIMMEL_SIGN_KEY stays the doc's"; fails=$((fails+1)); }

d="$tmp/arm-hold"; mk_arm_stub "$d" sgn-hold
arm "$d" sgn-hold HIMMEL_HOLD_KEY=PROJ-9001 "HIMMEL_HOLD_DOC=$tmp/doc.md"; rc=$?; wait_child "$d" || true
check "T1 no holds: exit 0" "$rc" "0"
[ ! -e "$d/holds.py.called" ] && echo "ok - T1 no holds: holds.py never called" || { echo "FAIL - T1 no holds: holds.py never called"; fails=$((fails+1)); }
[ -s "$d/child-env" ] && echo "ok - T1 no holds: the child ran (positive control)" || { echo "FAIL - T1 no holds: the child ran (positive control)"; fails=$((fails+1)); }
child_has "$d" HIMMEL_HOLD_KEY && { echo "FAIL - T1 no holds: HIMMEL_HOLD_KEY reached the child"; fails=$((fails+1)); } || echo "ok - T1 no holds: HIMMEL_HOLD_KEY did not reach the child"

d="$tmp/arm-tab"; mk_arm_stub "$d" sgn-tab
arm "$d" sgn-tab HIMMEL_WORKER_SESSION_TABS=1 HIMMEL_CONSOLE_NAME=chiefx; rc=$?; wait_child "$d" || true
check "T1 tab row: exit 0" "$rc" "0"
contains "T1 tab row: its own window (--separate)" "$(cat "$d/record" 2>/dev/null)" "--separate"
[ ! -e "$d/qdbus-calls" ] && echo "ok - T1 tab row: no tab opened in the chief's window" || { echo "FAIL - T1 tab row: no tab opened in the chief's window"; fails=$((fails+1)); }

sj="$(bash "$HERE/../lanes/profile-settings.sh" signer)"
check "T2 profile: resolves" "$?" "0"
check "T2 profile: no lean-skills" "$(jq -r '.enabledPlugins["lean-skills@himmel"] // false' "$sj")" "false"
check "T2 profile: the listed deny tools" "$(jq -r '.permissions.deny | join(",")' "$sj")" "$(jq -r '.profiles.signer.denyTools | join(",")' "$HERE/../lanes/plugin-profiles.json")"
check "T2 profile: no MCP server" "$(jq -c '.mcpServers | keys' "$(bash "$HERE/../lanes/profile-settings.sh" signer --mcp-config)")" "[]"

out="$(dry "$tmp/plug-lag" "$tmp/doc.md")"; rc=$?
check "T2 lagging plugin (no HIMMEL_SIGNER in the guard): exit 2" "$rc" "2"
contains "T2 lagging plugin: names mode 3" "$out" "mode 3"
out="$(dry "$tmp/plug-nowire" "$tmp/doc.md")"; rc=$?
check "T2 plugin whose hooks.json does not wire the guard: exit 2" "$rc" "2"
out="$(dry "$tmp/plug-comment" "$tmp/doc.md")"; rc=$?
check "T2 guard that names HIMMEL_SIGNER only in a comment: exit 2" "$rc" "2"
out="$(dry "$tmp/plug-top" "$tmp/doc.md")"; rc=$?
check "T2 a hooks.json command outside hooks.PreToolUse: exit 2" "$rc" "2"
out="$(dry "$tmp/plug-mention" "$tmp/doc.md")"; rc=$?
check "T2 hooks.json that mentions the guard without registering it: exit 2" "$rc" "2"
out="$(dry "$tmp/plug-missing" "$tmp/doc.md")"; rc=$?
check "T2 plugin root that does not exist: exit 2" "$rc" "2"

cat > "$tmp/installed.json" <<EOF
{"plugins": {"himmel-ops@himmel": [{"scope": "project", "installPath": "$tmp/plug-lag"}, {"scope": "user", "installPath": "$tmp/plug-ok"}]}}
EOF
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$tmp/installed.json" HEADED_ARM_LAUNCHER=claude JIRA_PROJECT_KEY=HIMMEL HEADED_ARM_REPO="$tmp/repo" KONSOLE_CMD="$tmp/stubs/konsole" PGREP_CMD="$tmp/stubs/pgrep" \
    bash "$SCRIPT" --dry-run --role signer HIMMEL-sgn-res "$tmp/doc.md" "$tmp/sig-never" "$PAST" "$tmp/dlog" 2>&1)"; rc=$?
check "T2 resolution: the user-scope install is the one read: exit 0" "$rc" "0"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$tmp/none.json" HEADED_ARM_LAUNCHER=claude HEADED_ARM_REPO="$tmp/repo" KONSOLE_CMD="$tmp/stubs/konsole" PGREP_CMD="$tmp/stubs/pgrep" \
    bash "$SCRIPT" --dry-run --role signer HIMMEL-sgn-res "$tmp/doc.md" "$tmp/sig-never" "$PAST" "$tmp/dlog" 2>&1)"; rc=$?
check "T2 resolution: no installed himmel-ops: exit 2" "$rc" "2"

for h in release key spec plan spec-return plan-return lock-token; do
    mk_doc "$tmp/doc-no-$h.md" "$h"
    out="$(dry "$tmp/plug-ok" "$tmp/doc-no-$h.md")"; rc=$?
    check "T2 missing sign-$h: exit 2" "$rc" "2"
    contains "T2 missing sign-$h: names the line" "$out" "sign-$h:"
done

out="$(DRY_LAUNCHER=/x/claude-openrouter dry "$tmp/plug-ok" "$tmp/doc.md")"; rc=$?
check "T2 non-native launcher: exit 2" "$rc" "2"
contains "T2 non-native launcher: says so" "$out" "native claude"

bash "$SCRIPT" --dry-run --role bogus a b c d e >/dev/null 2>&1; rc=$?
check "T2 a bad role still exits 2" "$rc" "2"

primary="${HIMMEL_REPO:-$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null | sed 's#/\.git$##')}"
dist="$primary/scripts/jira/dist/release/fence-ancestry.js"
[ -f "$dist" ] || dist="$REPO_ROOT/scripts/jira/src/release/fence-ancestry.ts"
if [ ! -f "$dist" ]; then
    echo "FAIL - T3: neither the primary checkout's built dist nor $dist exists. T3 never skips."
    fails=$((fails+1))
else
    cat > "$tmp/walk.mjs" <<'EOF'
import { mkdirSync, mkdtempSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const [dist, ...kvs] = process.argv.slice(2);
const { walk } = await import(dist);
const HOST = 'pid:[4026531836] user:[4026531837]';
const uid = process.getuid();
const root = mkdtempSync(join(tmpdir(), 'signer-proc-'));
const procs = [[300, 200, {}], [200, 100, Object.fromEntries(kvs.map((kv) => [kv.slice(0, kv.indexOf('=')), kv.slice(kv.indexOf('=') + 1)]))], [100, 1, {}], [1, 0, null]];
for (const [pid, ppid, env] of procs) {
  const d = join(root, String(pid)); mkdirSync(d);
  writeFileSync(join(d, 'status'), `Name:\tp\nPid:\t${pid}\nPPid:\t${ppid}\nUid:\t${pid === 1 ? 0 : uid}\t0\t0\t0\nNSpid:\t${pid}\n`);
  if (env !== null) writeFileSync(join(d, 'environ'), Object.entries({ PATH: '/usr/bin', ...env }).map(([k, v]) => `${k}=${v}\0`).join(''));
  writeFileSync(join(d, 'cmdline'), 'node\0x.js\0');
}
mkdirSync(join(root, '300', 'ns'));
symlinkSync('pid:[4026531836]', join(root, '300', 'ns', 'pid'));
symlinkSync('user:[4026531837]', join(root, '300', 'ns', 'user'));
symlinkSync('300', join(root, 'self'));
writeFileSync(join(root, 'host-ns-ref'), `${HOST}\n`);
console.log(JSON.stringify(walk({ procRoot: root, hostNsPath: join(root, 'host-ns-ref'), platform: 'linux', execArgv: [], env: {} })));
EOF
    sig_kvs=()
    for tok in $envline; do
        case "$tok" in HIMMEL_SIGN*=*|CLAUDE_CODE_EFFORT_LEVEL=*|WORKER_SESSION_JIRA_STATUS=*) sig_kvs+=("$tok") ;; esac
    done
    r_sig="$(TMPDIR="$tmp" node --experimental-strip-types "$tmp/walk.mjs" "$dist" "${sig_kvs[@]}" 2>&1)"
    contains "T3 walk: an ancestor with the signer env is allowed" "$r_sig" '"stop":"allow"'
    r_leg="$(TMPDIR="$tmp" node --experimental-strip-types "$tmp/walk.mjs" "$dist" HIMMEL_CONSOLE_LEG=1 2>&1)"
    contains "T3 walk: the worker control (HIMMEL_CONSOLE_LEG=1) is refused" "$r_leg" '"stop":"refuse"'
    contains "T3 walk: the refusal names the marker" "$r_leg" 'HIMMEL_CONSOLE_LEG=1'
fi

echo
if [ "$fails" -eq 0 ]; then echo "PASS: test-headed-arm-signer.sh"; exit 0; fi
echo "FAIL: test-headed-arm-signer.sh ($fails failed)"
exit 1
