#!/usr/bin/env bash
# expires: 2026-12-14
# needs: station
base="$HOME/.claude/plugins/cache/himmel/himmel-ops"
[ -d "$base" ] || { echo "no himmel-ops plugin installed under $base"; exit 2; }
hooks=""
for d in "$base"/*/hooks; do
    [ -d "$d" ] || continue
    if [ -z "$hooks" ] || [ "$d" -nt "$hooks" ]; then hooks="$d"; fi
done
[ -n "$hooks" ] || { echo "no installed himmel-ops version has a hooks folder"; exit 2; }
runner="$hooks/run-hook-with-bash.js"
guard="$hooks/guard-rm-writes.sh"
[ -f "$runner" ] && [ -f "$guard" ] || { echo "the installed plugin at $hooks has no runner or no guard-rm-writes.sh"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "no node on this station: the plugin hook runner cannot run"; exit 2; }
grep -q 'HIMMEL_SIGNER' "$guard" || { echo "the installed guard-rm-writes.sh has no signer mode yet: the station update has not reached it"; exit 2; }
out="$TMPDIR/hook-out.txt"
payload="{\"hook_event_name\":\"PreToolUse\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git push origin main\"},\"session_id\":\"proof-signer\",\"cwd\":\"$TMPDIR\"}"
printf '%s' "$payload" | HIMMEL_SIGNER=1 CLAUDE_PLUGIN_ROOT="${hooks%/hooks}" node "$runner" --optional "$guard" > "$out" 2>&1
rc=$?
echo "installed hook at $hooks, a denied call from a signer session exited $rc"
if grep -q '"permissionDecision":"deny"' "$out" && grep -q 'signer write-deny: ' "$out"; then
    echo "the installed hook denied it with the signer text:"
    head -c 400 "$out"
    echo
    exit 0
fi
echo "the installed hook did not return the signer deny text; it printed:"
head -c 400 "$out"
echo
exit 1
