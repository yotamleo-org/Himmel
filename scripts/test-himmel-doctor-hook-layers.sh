#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C is the pass/fail idiom; the planted hooks.json keeps a literal ${CLAUDE_PLUGIN_ROOT}
# test-himmel-doctor-hook-layers.sh — each guard hook runs once per call.
#   1. doctor C81-hook-layers WARNs when one hook script is wired from two layers
#      (user settings, project settings, an enabled plugin) and stays OK for a skip-aware
#      user entry (guardrail-skip-in-himmel.js) or a skip-aware plugin entry.
#   2. himmelctl still wires the trio at user scope when the user layer has no trio, even if
#      the project layer wires it; the probe reads a self-skipping user entry as present.
#   3. the himmel-guard plugin command exits 0 without running when the project layer wires
#      block-destructive-commands, and still runs it otherwise.
# Every fixture lives under a temp dir; the real HOME and settings are never read.
# Run: bash scripts/test-himmel-doctor-hook-layers.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/scripts/himmel-doctor.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
has_not() { case "$2" in *"$3"*) fail "$1 (unexpected '$3' in: $2)" ;; *) pass "$1" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/doctor-hook-layers-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT

PROJ="$WORK/root"
mkdir -p "$PROJ/.claude" "$WORK/home" "$WORK/claude"
ln -s "$ROOT/scripts" "$PROJ/scripts"
cat > "$PROJ/.claude/settings.json" <<'JSON'
{"hooks":{
 "PreToolUse":[
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-read-secrets.sh\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-destructive-commands.sh\""}]},
  {"matcher":"Edit|Write","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh\""}]}],
 "SessionStart":[{"hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/inject-initiative.sh\""}]}]}}
JSON

raw_cmd() { printf 'if [ -f "/x/scripts/hooks/%s" ]; then bash "/x/scripts/hooks/%s"; else exit 0; fi' "$1" "$1"; }
user_settings() {
    printf '{"hooks":%s%s}' "$1" "${2:-}" > "$WORK/claude/settings.json"
}
doctor() { HOME="$WORK/home" CLAUDE_DIR="$WORK/claude" bash "$DOC" --root "$PROJ" --only C81 --no-color 2>&1; }

echo "== C81: one script wired from user AND project -> WARN naming it =="
user_settings "$(jq -cn --arg c "$(raw_cmd auto-approve-safe-bash.sh)" '{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]}]}')"
out="$(doctor)"; rc=$?
has "C81 two layers -> WARN row" "$out" "WARN C81-hook-layers"
has "C81 names the script" "$out" "auto-approve-safe-bash.sh"
has "C81 names both layers" "$out" "user"
has "C81 names the project layer" "$out" "project"

echo "== C81: SessionStart script wired from both layers -> WARN =="
user_settings "$(jq -cn --arg c "$(raw_cmd inject-initiative.sh)" '{SessionStart:[{hooks:[{type:"command",command:$c}]}]}')"
out="$(doctor)"
has "C81 inject-initiative doubled -> WARN" "$out" "WARN C81-hook-layers"
has "C81 names inject-initiative.sh" "$out" "inject-initiative.sh"

echo "== C81: user layer carries nothing the project wires -> OK =="
user_settings '{}'
out="$(doctor)"
has "C81 single layer -> OK" "$out" "OK   C81-hook-layers"

echo "== C81: skip-aware user entry (guardrail-skip-in-himmel.js) is not a duplicate =="
user_settings "$(jq -cn '{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"node \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]}]}')"
out="$(doctor)"
has "C81 wrapped user entry -> OK" "$out" "OK   C81-hook-layers"

echo "== C81: enabled plugin wiring a script the project wires -> WARN; guarded plugin -> OK =="
PLUG="$WORK/claude/plugins/cache/himmel/himmel-guard/0.1.5/hooks"
mkdir -p "$PLUG"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash|PowerShell","hooks":[{"type":"command","command":"bash \\"${CLAUDE_PLUGIN_ROOT}/hooks/block-destructive-commands.sh\\"","timeout":15}]}]}}\n' > "$PLUG/hooks.json"
user_settings '{}' ',"enabledPlugins":{"himmel-guard@himmel":true}'
out="$(doctor)"
has "C81 plugin doubles the project -> WARN" "$out" "WARN C81-hook-layers"
has "C81 names the script" "$out" "block-destructive-commands.sh"
has "C81 names the plugin layer" "$out" "plugin:himmel-guard"
cp "$ROOT/marketplace/plugins/himmel-guard/hooks/hooks.json" "$PLUG/hooks.json"
out="$(doctor)"
has "C81 shipped himmel-guard hooks.json -> OK" "$out" "OK   C81-hook-layers"
user_settings '{}' ',"enabledPlugins":{"himmel-guard@himmel":false}'
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash \\"${CLAUDE_PLUGIN_ROOT}/hooks/block-destructive-commands.sh\\""}]}]}}\n' > "$PLUG/hooks.json"
out="$(doctor)"
has "C81 disabled plugin is not a layer -> OK" "$out" "OK   C81-hook-layers"
echo "== C81: a plugin enabled only in the local file duplicates the project -> WARN =="
user_settings '{}'
printf '{"enabledPlugins":{"himmel-guard@himmel":true}}\n' > "$PROJ/.claude/settings.local.json"
out="$(doctor)"
has "C81 local-only plugin doubles the project -> WARN" "$out" "WARN C81-hook-layers"
has "C81 names the local-enabled plugin layer" "$out" "plugin:himmel-guard"
printf '{"enabledPlugins":{"himmel-guard@himmel":false}}\n' > "$PROJ/.claude/settings.local.json"
user_settings '{}' ',"enabledPlugins":{"himmel-guard@himmel":true}'
out="$(doctor)"
has "C81 a local false overrides a user true -> OK" "$out" "OK   C81-hook-layers"
jq -n --arg c "$(raw_cmd block-edit-on-main.sh)" '{hooks:{PreToolUse:[{matcher:"Edit",hooks:[{type:"command",command:$c}]}]}}' > "$PROJ/.claude/settings.local.json"
user_settings '{}'
out="$(doctor)"
has "C81 a hook wired in the local file is a layer" "$out" "project+local"
printf '{"enabledPlugins":[]}\n' > "$PROJ/.claude/settings.local.json"
user_settings '{}' ',"enabledPlugins":{"himmel-guard@himmel":true}'
out="$(doctor)"
has "C81 a non-object local enabledPlugins does not hide the user's duplicate -> WARN" "$out" "WARN C81-hook-layers"
rm -f "$PROJ/.claude/settings.local.json"
echo "== C81: himmel-ops walled-host hook goes quiet when the project wires its shim -> OK =="
jq '.hooks.PreToolUse += [{matcher:"WebFetch",hooks:[{type:"command",command:"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/redirect-webfetch-walled-hosts.sh\""}]}]' "$PROJ/.claude/settings.json" > "$WORK/proj-wf.json" && cp "$WORK/proj-wf.json" "$PROJ/.claude/settings.json"
OPS="$WORK/claude/plugins/cache/himmel/himmel-ops/0.0.1/hooks"
mkdir -p "$OPS"
cp "$ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json" "$ROOT/marketplace/plugins/himmel-ops/hooks/redirect-webfetch-walled-hosts.sh" "$OPS/"
user_settings '{}' ',"enabledPlugins":{"himmel-ops@himmel":true}'
out="$(doctor)"
has "C81 quiet-marked himmel-ops walled-host hook -> OK" "$out" "OK   C81-hook-layers"
echo "== C81: a himmel-guard copy that skips beside himmel-ops is not a second run -> OK =="
cp "$ROOT/marketplace/plugins/himmel-guard/hooks/hooks.json" "$PLUG/hooks.json"
BOTH=',"enabledPlugins":{"himmel-guard@himmel":true,"himmel-ops@himmel":true}'
user_settings '{}' "$BOTH"
out="$(doctor)"
has "C81 skipping plugin copies are not reported" "$out" "OK   C81-hook-layers"
user_settings "$(jq -cn --arg c "$(raw_cmd block-docker-privesc.sh)" '{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]}]}')" "$BOTH"
out="$(doctor)"
has "C81 a really doubled guard is still reported" "$out" "block-docker-privesc.sh on PreToolUse (user+plugin:himmel-ops)"
user_settings '{}'
echo "== C81 and C133 give one advice for a user entry =="
user_settings "$(jq -cn --arg c "$(raw_cmd block-edit-on-main.sh)" '{PreToolUse:[{matcher:"Edit",hooks:[{type:"command",command:$c}]}]}')"
advice="leave it until the given-scopes migration removes it; unwiring it by hand first leaves projects without it"
out="$(doctor)"
has "C81 gives the leave-it advice" "$out" "$advice"
has "C133 gives the same advice" "$(HOME="$WORK/home" CLAUDE_DIR="$WORK/claude" bash "$DOC" --root "$PROJ" --only C133 --no-color 2>&1)" "$advice"
has_not "C81 no longer names the script that removes the entry" "$out" "unwire-pretooluse-hooks.sh"
has_not "C81 WARN no longer offers guardrail-block-global" "$out" "guardrail-block-global"

hb_doctor() { HOME="$WORK/home" CLAUDE_DIR="$WORK/claude" bash "$DOC" --root "$1" --only C85 --no-color 2>&1; }
echo "== C85: project settings without the self-heartbeat hook -> FAIL naming the wiring script =="
out="$(hb_doctor "$PROJ")"; rc=$?
has "C85 hook unwired -> FAIL row" "$out" "FAIL C85-self-heartbeat"
has "C85 names the wiring script" "$out" "wire-session-telemetry-hooks.mjs"
[ "$rc" -ne 0 ] && pass "C85 hook unwired -> doctor exits non-zero" || fail "C85 hook unwired -> doctor exit $rc"
echo "== C85: the canonical entry the wiring script writes -> OK =="
HBPROJ="$WORK/hb-root"
WIRE="$ROOT/scripts/observability/wire-session-telemetry-hooks.mjs"
mkdir -p "$HBPROJ/.claude"
ln -s "$ROOT/scripts" "$HBPROJ/scripts"
jq -n '{hooks:{}}' > "$HBPROJ/.claude/settings.json"
node "$WIRE" "$HBPROJ/.claude/settings.json" >/dev/null 2>&1 && pass "C85 the wiring script exits 0 on the unwired fixture" || fail "C85 the wiring script failed on the unwired fixture"
out="$(hb_doctor "$HBPROJ")"; rc=$?
has "C85 hook wired by the wiring script -> OK row" "$out" "OK   C85-self-heartbeat"
[ "$rc" -eq 0 ] && pass "C85 hook wired -> doctor exits 0" || fail "C85 hook wired -> doctor exit $rc"
echo "== C85: the entry moved into a matcher group that fires for one tool only -> FAIL =="
cp "$HBPROJ/.claude/settings.json" "$WORK/hb-wired.json"
jq '(.hooks.PostToolUse[] | select(any(.hooks[]?; (.command // "") | contains("self-heartbeat")))) += {matcher:"Agent"}' "$WORK/hb-wired.json" > "$HBPROJ/.claude/settings.json"
out="$(hb_doctor "$HBPROJ")"
has "C85 hook behind an Agent-only matcher -> FAIL row" "$out" "FAIL C85-self-heartbeat"
cp "$WORK/hb-wired.json" "$HBPROJ/.claude/settings.json"
echo "== C85: wired, but settings.local.json sets disableAllHooks -> FAIL =="
printf '{"disableAllHooks":true}\n' > "$HBPROJ/.claude/settings.local.json"
out="$(hb_doctor "$HBPROJ")"
has "C85 disableAllHooks -> FAIL row" "$out" "FAIL C85-self-heartbeat"
has "C85 names disableAllHooks" "$out" "disableAllHooks"
echo "== C85: user layer disableAllHooks true, project local layer sets false -> the higher layer wins -> OK =="
printf '{"disableAllHooks":true}\n' > "$WORK/claude/settings.json"
printf '{"disableAllHooks":false}\n' > "$HBPROJ/.claude/settings.local.json"
out="$(hb_doctor "$HBPROJ")"
has "C85 user true overridden by local false -> OK row" "$out" "OK   C85-self-heartbeat"
echo "== C85: user layer disableAllHooks true and nothing higher sets it -> FAIL =="
rm -f "$HBPROJ/.claude/settings.local.json"
out="$(hb_doctor "$HBPROJ")"
has "C85 user-level disableAllHooks -> FAIL row" "$out" "FAIL C85-self-heartbeat"
rm -f "$WORK/claude/settings.json"
echo "== C85: wired, then removed (--off) -> FAIL again =="
node "$WIRE" --off "$HBPROJ/.claude/settings.json" >/dev/null 2>&1 && pass "C85 the wiring script --off exits 0" || fail "C85 the wiring script --off failed"
out="$(hb_doctor "$HBPROJ")"; rc=$?
has "C85 hook removed -> FAIL row" "$out" "FAIL C85-self-heartbeat"
[ "$rc" -ne 0 ] && pass "C85 hook removed -> doctor exits non-zero" || fail "C85 hook removed -> doctor exit $rc"

export INSTALL_ENGINE_LIB="$ROOT/scripts/himmelctl/lib/install-engine.js"
export PROBES_LIB="$ROOT/scripts/himmelctl/lib/probes.js"
mkrepo() {
    mkdir -p "$1/scripts/lib" "$1/.claude"
    printf '#!/usr/bin/env bash\necho wired > "%s"\nexit 0\n' "$WORK/marker-$(basename "$1")" > "$1/scripts/lib/wire-pretooluse-hooks.sh"
    if [ "$2" = 1 ]; then
        cat > "$1/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/auto-approve-safe-bash.sh\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-read-secrets.sh\""}]},{"matcher":"Edit","hooks":[{"type":"command","command":"bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/block-edit-on-main.sh\""}]}]}}
JSON
    fi
}
mkrepo "$WORK/repo-owned" 1
mkrepo "$WORK/repo-bare" 0
mkdir -p "$WORK/uhome/.claude"; echo '{}' > "$WORK/uhome/.claude/settings.json"
install_run() {
    REPO="$1" UHOME="$WORK/uhome" node -e "
const { planInstall, runInstall } = require(process.env.INSTALL_ENGINE_LIB);
const items = [{ id: 'wiring-pretooluse', deps: [], install: { type: 'wire', target: 'pretooluse-hooks' } }];
const ctx = { repoRoot: process.env.REPO, scope: 'user', profile: 'core', targetPath: process.env.UHOME, env: { HOME: process.env.UHOME } };
const plan = planInstall(items, ctx);
console.log(JSON.stringify({ result: runInstall(plan, { dryRun: false }), plan: plan.map((p) => (p.args || []).join(' ')) }));
" 2>&1
}
echo "== install: user layer has no trio, project layer wires the trio -> the wire still runs =="
out="$(install_run "$WORK/repo-owned")"
[ -f "$WORK/marker-repo-owned" ] && pass "owned: wire-pretooluse-hooks.sh ran (no unguarded repo)" || fail "owned: the user-level wire was skipped ($out)"
echo "== install: no project entry -> user-scope wire runs =="
out="$(install_run "$WORK/repo-bare")"
[ -f "$WORK/marker-repo-bare" ] && pass "bare: wire-pretooluse-hooks.sh ran" || fail "bare: the wire did not run ($out)"

echo "== probe: a self-skipping user entry reads present, an empty user layer reads absent =="
probe_run() {
    REPO="$1" UHOME="$WORK/uhome" node -e "
const { runProbe } = require(process.env.PROBES_LIB);
const item = { id: 'wiring-pretooluse', probe: { type: 'settings-hooks', file: '.claude/settings.json', key: 'hooks.PreToolUse' } };
const r = runProbe(item, { repoRoot: process.env.REPO, scope: 'user', targetPath: process.env.UHOME, env: { HOME: process.env.UHOME } });
console.log(r.actual + ' | ' + r.detail);
" 2>&1
}
out="$(probe_run "$WORK/repo-owned")"
has "probe empty user layer, project wires trio -> present" "$out" "present"
has "probe empty user layer, project wires trio -> names the C81 double-wiring cost" "$out" "C81"
printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]}]}}' > "$WORK/uhome/.claude/settings.json"
out="$(probe_run "$WORK/repo-owned")"
has "probe partial user layer, project wires trio -> present" "$out" "present"
has "probe partial user layer, project wires trio -> names the C81 double-wiring cost" "$out" "C81"
out="$(probe_run "$WORK/repo-bare")"
has "probe partial user layer, project does not wire the trio -> degraded" "$out" "degraded"
wrapped="$(jq -cn '{hooks:{PreToolUse:[
  {matcher:"Bash",hooks:[{type:"command",command:"node \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]},
  {matcher:"Edit",hooks:[{type:"command",command:"node \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/block-edit-on-main.sh\""}]},
  {matcher:"Read",hooks:[{type:"command",command:"node \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/block-read-secrets.sh\""}]}]}}')"
printf '%s\n' "$wrapped" > "$WORK/uhome/.claude/settings.json"
out="$(probe_run "$WORK/repo-owned")"
has "probe wrapped user-level trio -> present" "$out" "present"

echo "== himmel-guard: command skips when the project layer wires block-destructive-commands =="
PLUGIN_ROOT="$ROOT/marketplace/plugins/himmel-guard"
cmd="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$PLUGIN_ROOT/hooks/hooks.json")"
payload='{"tool_name":"Bash","tool_input":{"command":"rm -rf /"},"cwd":"/tmp"}'
out="$(printf '%s' "$payload" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" CLAUDE_PROJECT_DIR="$PROJ" bash -c "$cmd" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && pass "project owns it -> plugin hook is a no-op (rc 0, no output)" || fail "project owns it -> rc=$rc out=$out"
mkdir -p "$WORK/bare-proj/.claude"; echo '{}' > "$WORK/bare-proj/.claude/settings.json"
out="$(printf '%s' "$payload" | CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" CLAUDE_PROJECT_DIR="$WORK/bare-proj" bash -c "$cmd" 2>&1)"; rc=$?
[ "$rc" -eq 2 ] && pass "no project entry -> plugin hook still refuses (rc 2)" || fail "no project entry -> rc=$rc out=$out"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failure(s)"; exit 1
