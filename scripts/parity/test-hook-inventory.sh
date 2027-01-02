#!/usr/bin/env bash
# Promise: a Claude hook added without a row in hook-inventory.tsv, or a wrong state in the private list, would go unnoticed.
# Usage: bash scripts/parity/test-hook-inventory.sh [--mapping <file>] [--show-open]
# The private list is looked up in this repo's handover bucket, specs/parity/hook-mapping.tsv.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
READER="$HERE/hook-inventory.mjs"
# shellcheck source=scripts/lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || exit 1

usage() { echo "usage: test-hook-inventory.sh [--mapping <file>] [--show-open]" >&2; exit 2; }

mapping=""
args=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --mapping) [ "$#" -ge 2 ] || usage; mapping="$2"; shift 2 ;;
        --show-open) args+=("$1"); shift ;;
        *) usage ;;
    esac
done

default_mapping() {
    # shellcheck source=scripts/lib/load-dotenv.sh
    . "$REPO/scripts/lib/load-dotenv.sh" || return 1
    # shellcheck source=scripts/lib/user-slug.sh
    . "$REPO/scripts/lib/user-slug.sh" || return 1
    # shellcheck source=scripts/lib/git-clean.sh
    . "$REPO/scripts/lib/git-clean.sh" || return 1
    # shellcheck source=scripts/lib/handover-path.sh
    . "$REPO/scripts/lib/handover-path.sh" || return 1
    local primary common root slug
    primary="$(_load_dotenv_primary_for "$REPO")" || return 1
    load_dotenv --root "$primary" HANDOVER_DIR USER_SLUG || return 1
    root="$(handover_root)" || return 1
    slug="$(cd "$REPO" && user_slug)" || return 1
    common="$(cd "$REPO" && git_env_scrub && git rev-parse --path-format=absolute --git-common-dir)" || return 1
    printf '%s/%s/%s/specs/parity/hook-mapping.tsv\n' "$root" "$slug" "$(basename "$(dirname "$common")")"
}

find_mapping() {
    mapping="$(default_mapping 2>/dev/null)" || { echo "NOTE: the look-up of the private list failed; it may exist." >&2; mapping=""; }
    [ -f "$mapping" ] || mapping=""
}

[ -n "$mapping" ] || find_mapping
[ -z "$mapping" ] || args+=(--mapping "$mapping")

fails=0
echo "== the hooks of this checkout"
node "$READER" ${args[@]+"${args[@]}"} || fails=1

echo "== the checker itself, on invented hooks"
tmp="$(tmpdir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
base="$tmp/base"
copy="$tmp/copy"
mkdir -p "$base/.claude" "$base/.chain" "$base/.arms" "$base/scripts/hooks" "$base/scripts/harnesses" \
    "$base/scripts/parity/fixtures" "$base/marketplace/plugins/demo/hooks" "$base/state/parity" "$base/state/decisions"

cat > "$base/.claude/settings.json" <<'EOF'
{"hooks": {
  "PreToolUse": [
    {"matcher": "Bash", "hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-node.sh\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" --chain \"$CLAUDE_PROJECT_DIR/hooks/demo-a.sh\" \"$CLAUDE_PROJECT_DIR/hooks/demo-b.sh\""}]},
    {"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-node.sh\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\" --chain \"$CLAUDE_PROJECT_DIR/hooks/demo-a.sh\""}]}
  ]
}}
EOF
cat > "$base/marketplace/plugins/demo/hooks/hooks.json" <<'EOF'
{"hooks": {
  "Stop": [{"hooks": [{"type": "command", "command": "node \"${CLAUDE_PLUGIN_ROOT}/run-hook-with-bash.js\" --optional \"${CLAUDE_PLUGIN_ROOT}/hooks/demo-c.sh\""}]}]
}}
EOF
cat > "$base/.chain/hooks.json" <<'EOF'
{"hooks": {
  "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "bash .chain/run-hook.sh --sandbox demo-a.sh"}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "bash .chain/run-hook.sh --sandbox --lifecycle demo-c.sh"}]}]
}}
EOF
cat > "$base/.arms/hooks.json" <<'EOF'
{"demo": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "sh -c 'exec bash \"$r/scripts/hooks/antigravity-hook-adapter.sh\" --event PreToolUse'"}]}]}}
EOF
cat > "$base/scripts/hooks/antigravity-hook-adapter.sh" <<'EOF'
case "$tool" in
    demo_shell)
        run_chain_with_payload gate "$payload" demo-a.sh \
            demo-d.sh
        ;;
esac
EOF
cat > "$base/scripts/harnesses/home.json" <<'EOF'
{"id": "home", "hook_config": ".claude/settings.json"}
EOF
cat > "$base/scripts/harnesses/chain.json" <<'EOF'
{"id": "chain", "hook_config": ".chain/hooks.json", "adapter": ".chain/codex-hook-adapter.sh",
 "tool_map": {"mcp_prefix": null, "tools": {"Bash": {"claude": "Bash"}, "patch": {"claude": "Edit"}}},
 "event_map": {"PreToolUse": "PreToolUse", "Stop": "Stop"}}
EOF
cat > "$base/scripts/harnesses/arms.json" <<'EOF'
{"id": "arms", "hook_config": ".arms/hooks.json", "adapter": "scripts/hooks/antigravity-hook-adapter.sh",
 "tool_map": {"mcp_prefix": null, "tools": {"demo_shell": {"claude": "Bash"}}},
 "event_map": {"PreToolUse": "PreToolUse"}}
EOF
tr '~' '\t' > "$base/scripts/parity/fixtures/hook-inventory.tsv" <<'EOF'
# invented
name~event~matcher~fail
demo-a~PreToolUse~Bash~closed
demo-a~PreToolUse~Edit|Write~closed
demo-b~PreToolUse~Bash~closed
demo-c~Stop~*~open
EOF
tr '~' '\t' > "$base/state/parity/hook-mapping.tsv" <<'EOF'
# invented
name~event~matcher~home~home_fail~chain~chain_fail~arms~arms_fail
demo-a~PreToolUse~Bash~wired~closed~wired~closed~wired~closed
demo-a~PreToolUse~Edit|Write~wired~closed~missing: DEMO-1~-~missing: none~-
demo-b~PreToolUse~Bash~wired~closed~proposed-exempt: demo reason~-~exempt: ruling-7~-
demo-c~Stop~*~wired~open~wired~open~compensated: DEMO-2 none-yet~-
demo-d~-~-~proposed-exempt: demo reason~-~missing: none~-~wired~closed
EOF
: > "$base/state/decisions/ruling-7-demo.md"

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/     /'; fails=1; }
fresh() { rm -rf "$copy"; cp -R "$base" "$copy"; }
swap() {
    FROM="$2" TO="$3" perl -0pi -e 's/\Q$ENV{FROM}\E/$ENV{TO}/ or die "text not found\n"' "$copy/$1" || { fails=1; echo "FAIL the fixture edit of $1"; }
}
cell() { swap state/parity/hook-mapping.tsv "$(printf '%s' "$1" | tr '~' '\t')" "$(printf '%s' "$2" | tr '~' '\t')"; }
run() { out="$(env -u CI node "$READER" --root "$copy" "$@" 2>&1)"; rc=$?; }
LIST=(--mapping "$copy/state/parity/hook-mapping.tsv")

public_red() {
    run
    if [ "$rc" -eq 1 ] && grep -qF "FAIL: $2" <<< "$out"; then ok "$1"; else bad "$1"; fi
}
private_red() {
    run "${LIST[@]}"
    if [ "$rc" -eq 1 ] && grep -qF 'FAIL: 1 row fails the private check;' <<< "$out" && ! grep -qF demo- <<< "$out"; then
        ok "$1: red, without a name"
    else
        bad "$1: red, without a name"
    fi
    run "${LIST[@]}" --show-open
    if [ "$rc" -eq 1 ] && [ "$(grep '^private: ' <<< "$out")" = "private: $2" ]; then ok "$1: its own reason"; else bad "$1: its own reason"; fi
}

fresh
run "${LIST[@]}"
if [ "$rc" -eq 0 ] && grep -qF 'ok: 5 rows of the private list agree' <<< "$out"; then ok "both lists agree"; else bad "both lists agree"; fi

fresh; rm "$copy/scripts/parity/fixtures/hook-inventory.tsv"
public_red "no public list" "scripts/parity/fixtures/hook-inventory.tsv is missing"
fresh; swap scripts/parity/fixtures/hook-inventory.tsv "$(printf 'demo-b\tPreToolUse\tBash\tclosed')" ""
public_red "a row removed from the public list" "hook without a row: demo-b (PreToolUse, Bash)"
fresh; swap .claude/settings.json '/hooks/demo-b.sh\""' '/hooks/demo-b.sh\" \"/hooks/demo-new.sh\""'
public_red "a hook added to the settings" "hook without a row: demo-new (PreToolUse, Bash)"
fresh; swap marketplace/plugins/demo/hooks/hooks.json demo-c.sh demo-new.sh
public_red "a hook added to a plugin" "hook without a row: demo-new (Stop, *)"
public_red "a row without a hook" "row without a hook: demo-c (Stop, *)"
fresh; swap scripts/parity/fixtures/hook-inventory.tsv "$(printf 'Bash\tclosed')" "$(printf 'Bash\topen')"
public_red "a wrong fail mode" "wrong fail mode: demo-a (PreToolUse, Bash) is closed, the list says open"
fresh; swap scripts/parity/fixtures/hook-inventory.tsv "$(printf 'Stop\t*\topen')" "$(printf 'Stop\t*')"
public_red "a malformed public row" "malformed row: demo-c (Stop, *)"

fresh; cell 'missing: DEMO-1' ''
private_red "a missing status" 'no status: demo-a PreToolUse Edit|Write [chain]'
fresh; cell 'proposed-exempt: demo reason~-~exempt' 'wired~closed~exempt'
private_red "a wrong wired" 'marked wired, but not wired: demo-b PreToolUse Bash [chain]'
fresh; cell 'closed~wired~closed~wired~closed' 'closed~missing: none~-~wired~closed'
private_red "a real wiring not marked" 'wired, but not marked wired: demo-a PreToolUse Bash [chain]'
fresh; swap .chain/hooks.json '--sandbox demo-a.sh' '--sandbox chain:before'
printf 'before 60 Bash: demo-a.sh\n' > "$copy/.chain/hook-chains.conf"
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "an entry that names a chain wires the checks of its list"; else bad "an entry that names a chain wires the checks of its list"; fi
printf 'before 60 Bash: demo-b.sh\n' > "$copy/.chain/hook-chains.conf"
run "${LIST[@]}" --show-open
if [ "$rc" -eq 1 ] && grep -qF 'marked wired, but not wired: demo-a PreToolUse Bash [chain]' <<< "$out"; then ok "a check that left the chain list is not wired"; else bad "a check that left the chain list is not wired"; fi
fresh; swap .chain/hooks.json '--sandbox demo-a.sh' '--sandbox --lifecycle demo-a.sh'
cell 'closed~wired~closed~wired~closed' 'closed~wired~open~wired~closed'
private_red "a refusing hook wired to fail open" 'refuses in Claude, fails open here: demo-a PreToolUse Bash [chain]'
fresh; cell 'Stop~*~wired~open~wired~open' 'Stop~*~wired~open~wired~closed'
private_red "a wrong fail mode of a harness" 'wrong fail mode: demo-c Stop * [chain]'
fresh; rm "$copy/state/decisions/ruling-7-demo.md"
private_red "an exemption without a decision file" 'exempt without a decision file: demo-b PreToolUse Bash [arms]'
fresh; cell 'compensated: DEMO-2 none-yet' 'compensated: later'
private_red "a malformed status" 'malformed row: demo-c Stop * [arms]'
fresh; cell 'demo-d~-~-' 'demo-d~-~Bash'
run "${LIST[@]}" --show-open
if [ "$rc" -eq 1 ] && grep -qF 'private: malformed row: demo-d - Bash' <<< "$out"; then ok "a malformed key"; else bad "a malformed key"; fi
fresh; cell 'demo-c~Stop~*~wired~open~wired~open~compensated: DEMO-2 none-yet~-' '#'
private_red "a hook without a private row" 'hook without a row: demo-c Stop *'
fresh; printf '{"id": "late", "hook_config": null}\n' > "$copy/scripts/harnesses/late.json"
run "${LIST[@]}"
if [ "$rc" -eq 1 ] && grep -qF 'FAIL: 5 rows fail the private check;' <<< "$out"; then ok "a harness registered later needs a status in every row"; else bad "a harness registered later needs a status in every row"; fi

fresh; swap .claude/settings.json '/hooks/demo-b.sh\""' '/hooks/demo-b.sh\" || true"'
public_red "a chain whose failure is swallowed fails open" "wrong fail mode: demo-b (PreToolUse, Bash) is open, the list says closed"
fresh; swap .claude/settings.json '"PreToolUse": [' '"PreToolUse": [{"matcher": "Write", "hooks": [{"type": "command", "command": "node /hooks/run-hook-with-bash.js --chain --entry-timeout-s=180 --each \"/hooks/demo-g.sh\" --optional \"/hooks/demo-h.sh\" --optional --fail-closed-when \"X=1\" \"/hooks/demo-i.sh\""}]}, '
printf 'demo-%s\tPreToolUse\tWrite\t%s\n' g open h open i closed-when:X=1 >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
run
if [ "$rc" -eq 0 ]; then ok "a member of an --each chain fails open unless it says otherwise"; else bad "a member of an --each chain fails open unless it says otherwise"; fi
fresh; swap .claude/settings.json '"PreToolUse": [' '"PreToolUse": [{"matcher": "Write", "hooks": [{"type": "command", "command": "bash /hooks/demo-j.sh", "onFailure": "block"}]}, '
printf 'demo-j\tPreToolUse\tWrite\tclosed\n' >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
run
if [ "$rc" -eq 0 ]; then ok "an entry that blocks on failure fails closed"; else bad "an entry that blocks on failure fails closed"; fi
fresh; swap marketplace/plugins/demo/hooks/hooks.json '--optional' '--chain'
public_red "a stop chain fails closed" "wrong fail mode: demo-c (Stop, *) is closed, the list says open"
fresh; swap marketplace/plugins/demo/hooks/hooks.json '"Stop": [{"hooks": [' '"Stop": [{"hooks": [{"type": "prompt", "prompt": "demo"}, '
public_red "a prompt hook needs a row" "hook without a row: prompt-hook-89e495e7 (Stop, *)"
printf 'prompt-hook-89e495e7\tStop\t*\topen\n' >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
run
if [ "$rc" -eq 0 ]; then ok "a row for a prompt hook passes"; else bad "a row for a prompt hook passes"; fi
fresh
swap .claude/settings.json '"PreToolUse": [' '"PostToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "bash /hooks/demo-e.sh"}]}], "PreToolUse": ['
swap .chain/hooks.json '--lifecycle demo-c.sh' '--lifecycle demo-c.sh+demo-e.sh'
printf 'demo-e\tPostToolUse\tBash\topen\n' >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
printf 'demo-e\tPostToolUse\tBash\twired\topen\twired\topen\tmissing: none\t-\n' >> "$copy/state/parity/hook-mapping.tsv"
private_red "a tool hook moved to another event" 'marked wired, but not wired: demo-e PostToolUse Bash [chain]'
fresh; swap .chain/hooks.json '"PreToolUse": [' '"PreToolUse": [{"matcher": "patch", "hooks": [{"type": "command", "command": "bash .chain/run-hook.sh demo-a.sh"}]}, '
cell 'Edit|Write~wired~closed~missing: DEMO-1~-' 'Edit|Write~wired~closed~wired~closed'
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "a matcher in the harness's own tool name"; else bad "a matcher in the harness's own tool name"; fi
swap .chain/hooks.json '"matcher": "patch"' '"matcher": "Edit"'
private_red "a matcher that misses the harness's tool" 'marked wired, but not wired: demo-a PreToolUse Edit|Write [chain]'
fresh; swap scripts/hooks/antigravity-hook-adapter.sh "$(printf 'demo-a.sh \\\n            demo-d.sh')" 'demo-a.sh # demo-d.sh'
private_red "a name in a trailing comment is not wired" 'row without a hook: demo-d - -'
fresh; perl -pi -e 's/\n/\r\n/' "$copy/state/parity/hook-mapping.tsv"
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "a list with CRLF line endings"; else bad "a list with CRLF line endings"; fi
fresh; cell 'arms_fail' 'arms_fail~arms_fail'
run "${LIST[@]}"
if [ "$rc" -eq 2 ] && grep -qF 'names a column twice' <<< "$out"; then ok "a column named twice is refused"; else bad "a column named twice is refused"; fi
fresh; rm "$copy/state/decisions/ruling-7-demo.md"; mkdir "$copy/state/decisions/ruling-7-attachments"
private_red "a folder is not a decision file" 'exempt without a decision file: demo-b PreToolUse Bash [arms]'
out="$(default_mapping() { return 1; }; mapping=""; find_mapping 2>&1)"
if grep -qF 'NOTE: the look-up of the private list failed' <<< "$out"; then ok "a failed look-up of the private list is said"; else bad "a failed look-up of the private list is said"; fi

fresh; ln -s "$HERE" "$tmp/link"
out="$(env -u CI node "$tmp/link/hook-inventory.mjs" --root "$copy" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && grep -qF 'Claude hooks agree with' <<< "$out"; then ok "run through a linked folder: the check still runs"; else bad "run through a linked folder: the check still runs"; fi
fresh; swap .claude/settings.json '/hooks/demo-b.sh\""' '/hooks/demo-b.sh\" || echo \"hook failed\""'
public_red "a chain whose failure only prints a line fails open" "wrong fail mode: demo-b (PreToolUse, Bash) is open, the list says closed"
fresh; swap .claude/settings.json '/hooks/demo-b.sh\""' '/hooks/demo-b.sh\" || echo \"hook failed\";"'
public_red "...and with a closing semicolon" "wrong fail mode: demo-b (PreToolUse, Bash) is open, the list says closed"
fresh; swap marketplace/plugins/demo/hooks/hooks.json '"Stop": [{"hooks": [' '"Stop": [{"hooks": [{"type": "agent","prompt": "demo"}, {"type": "http", "url": "http://localhost/demo"}, '
run
if [ "$rc" -eq 1 ] && grep -qF 'hook without a row: agent-hook-89e495e7 (Stop, *)' <<< "$out" && grep -qE 'hook without a row: http-hook-[0-9a-f]{8} \(Stop, \*\)' <<< "$out"; then ok "an agent and an http hook each need a row"; else bad "an agent and an http hook each need a row"; fi

fresh
swap .claude/settings.json '"PreToolUse": [' '"PreToolUse": [{"matcher": "^(?!Bash$).*", "hooks": [{"type": "command", "command": "bash /hooks/demo-e.sh"}]}, '
swap scripts/harnesses/chain.json '"mcp_prefix": null' '"mcp_prefix": "mcp__<server>__<tool>"'
swap .chain/hooks.json '"PreToolUse": [' '"PreToolUse": [{"matcher": "patch", "hooks": [{"type": "command", "command": "bash .chain/run-hook.sh demo-e.sh"}]}, '
printf 'demo-e\tPreToolUse\t^(?!Bash$).*\topen\n' >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
printf 'demo-e\tPreToolUse\t^(?!Bash$).*\twired\topen\twired\tclosed\tmissing: none\t-\n' >> "$copy/state/parity/hook-mapping.tsv"
private_red "a harness that misses every MCP call of a not-Bash matcher" 'marked wired, but not wired: demo-e PreToolUse ^(?!Bash$).* [chain]'
swap .chain/hooks.json '"matcher": "patch"' '"matcher": "patch|mcp__.*"'
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "...and passes once it takes the MCP calls"; else bad "...and passes once it takes the MCP calls"; fi

fresh
swap .claude/settings.json '"PreToolUse": [' '"SessionStart": [{"matcher": "compact", "hooks": [{"type": "command", "command": "bash /hooks/demo-f.sh"}]}], "PreToolUse": ['
swap scripts/harnesses/chain.json '"Stop": "Stop"' '"Stop": "Stop", "SessionStart": "SessionStart"'
swap .chain/hooks.json '"Stop": [' '"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "bash .chain/run-hook.sh --lifecycle demo-f.sh"}]}], "Stop": ['
printf 'demo-f\tSessionStart\tcompact\topen\n' >> "$copy/scripts/parity/fixtures/hook-inventory.tsv"
printf 'demo-f\tSessionStart\tcompact\twired\topen\twired\topen\tmissing: none\t-\n' >> "$copy/state/parity/hook-mapping.tsv"
private_red "a start-up hook does not cover a compaction row" 'marked wired, but not wired: demo-f SessionStart compact [chain]'
swap .chain/hooks.json '"matcher": "startup"' '"matcher": "startup|compact"'
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "...and passes once its matcher takes compaction"; else bad "...and passes once its matcher takes compaction"; fi
swap .claude/settings.json '"matcher": "compact"' '"matcher": "^compact$"'
swap scripts/parity/fixtures/hook-inventory.tsv "$(printf 'SessionStart\tcompact')" "$(printf 'SessionStart\t^compact$')"
swap state/parity/hook-mapping.tsv "$(printf 'SessionStart\tcompact')" "$(printf 'SessionStart\t^compact$')"
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "an anchored start-up matcher is covered like the plain one"; else bad "an anchored start-up matcher is covered like the plain one"; fi
swap .chain/hooks.json '"matcher": "startup|compact"' '"matcher": "startup"'
private_red "a start-up hook does not cover anchored compaction" 'marked wired, but not wired: demo-f SessionStart ^compact$ [chain]'

fresh
printf 'run_mcp_gate() {\n    chain=(demo-a.sh)\n}\n' >> "$copy/scripts/hooks/antigravity-hook-adapter.sh"
run "${LIST[@]}"
if [ "$rc" -eq 2 ] && grep -qF 'defines run_mcp_gate and never calls it' <<< "$out"; then ok "an MCP gate that is never called is refused"; else bad "an MCP gate that is never called is refused"; fi
printf 'run_mcp_gate "srv" "tool"\n' >> "$copy/scripts/hooks/antigravity-hook-adapter.sh"
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "...and a called one passes"; else bad "...and a called one passes"; fi
fresh
printf 'run_mcp_gate() {\n    chain=(demo-a.sh)\n}\n%s\n' "echo 'run_mcp_gate \"srv\" \"tool\"'" >> "$copy/scripts/hooks/antigravity-hook-adapter.sh"
run "${LIST[@]}"
if [ "$rc" -eq 2 ] && grep -qF 'defines run_mcp_gate and never calls it' <<< "$out"; then ok "a quoted mention of the gate is not a call"; else bad "a quoted mention of the gate is not a call"; fi
fresh || exit 1
cat >> "$copy/scripts/hooks/antigravity-hook-adapter.sh" <<'EOF' || exit 1
run_mcp_gate() {
    chain=(demo-a.sh)
}
case "$tool" in
    *_*) run_mcp_gate 'srv' 'tool' ;;
esac
EOF
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "a single-quoted call after a case label counts"; else bad "a single-quoted call after a case label counts"; fi

fresh || exit 1
cat >> "$copy/scripts/hooks/antigravity-hook-adapter.sh" <<'EOF' || exit 1
run_mcp_gate() {
    chain=(demo-a.sh)
}
if run_mcp_gate "$srv" "$tool"; then
    :
fi
EOF
run "${LIST[@]}"
if [ "$rc" -eq 0 ]; then ok "a gate call in an if condition counts"; else bad "a gate call in an if condition counts"; fi

fresh || exit 1
cat >> "$copy/scripts/hooks/antigravity-hook-adapter.sh" <<'EOF' || exit 1
run_mcp_gate() {
    chain=(demo-a.sh)
}
echo "1) run_mcp_gate 'srv' 'tool'"
EOF
run "${LIST[@]}"
if [ "$rc" -eq 2 ] && grep -qF 'defines run_mcp_gate and never calls it' <<< "$out"; then ok "a numbered message about the gate is not a call"; else bad "a numbered message about the gate is not a call"; fi

fresh
run
if [ "$rc" -eq 0 ] && grep -qF 'NOT CHECKED: the state per harness was not checked here' <<< "$out"; then ok "no private list: said plainly, exit 0"; else bad "no private list: said plainly, exit 0"; fi
run --mapping "$copy/absent.tsv"
if [ "$rc" -eq 2 ]; then ok "a named list that is absent: refused"; else bad "a named list that is absent: refused"; fi
run "${LIST[@]}" --show-open
if [ "$rc" -eq 0 ] && [ "$(grep -c '^open: ' <<< "$out")" -eq 2 ]; then ok "--show-open lists the proposed exemptions"; else bad "--show-open lists the proposed exemptions"; fi
out="$(CI=true node "$READER" --root "$copy" "${LIST[@]}" --show-open 2>&1)"; rc=$?
if [ "$rc" -eq 2 ] && ! grep -qF demo- <<< "$out"; then ok "--show-open is refused where CI is set"; else bad "--show-open is refused where CI is set"; fi

if [ "$fails" -eq 0 ]; then echo "PASS"; else echo "FAILED"; fi
exit "$fails"
