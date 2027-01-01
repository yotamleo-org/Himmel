#!/usr/bin/env bash
# Promise: a shipped profile whose declared skill, registry or MCP command is gone fails profile-e2e.sh closed and names it, and a clean set passes.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../.." && pwd -P)"
E2E="$HERE/profile-e2e.sh"
. "$REPO/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }
expect_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing '$3' in: $2)" ;; esac; }

[ -f "$E2E" ] || { bad "profile-e2e.sh exists"; echo "pass=$PASS fail=$FAIL"; exit 1; }

cat >"$T/agy.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --list) printf '%s\n' design creative ;;
  --resolve)
    if [ -n "${STUB_AGY_MISSING:-}" ] && [ "$3" = creative ]; then
      echo "antigravity-profiles: profile 'creative': skillAllow names with no skill on disk: $STUB_AGY_MISSING" >&2; exit 2
    fi ;;
esac
STUB
cat >"$T/codex.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --list) printf '%s\n' design creative ;;
  --dry-run)
    if [ -n "${STUB_CODEX_MISSING:-}" ] && [ "$3" = creative ]; then
      echo "codex-profiles: profile 'creative': required skill '$STUB_CODEX_MISSING' is not among the skills the Antigravity profile resolves" >&2; exit 2
    fi ;;
esac
STUB
cat >"$T/plugin.mjs" <<'STUB'
if (process.env.STUB_VALIDATE_BAD) { console.error('plugin-profiles: registry invalid'); process.exit(1); }
console.log('plugin-profiles: registry valid');
STUB
printf '{"profiles":{"design":{"mcpServers":{"a":{"command":"sh"}}},"creative":{"mcpServers":{"a":{"command":"sh"}}}}}' >"$T/reg-ok.json"
printf '{"profiles":{"design":{"mcpServers":{"a":{"command":"sh"}}},"creative":{"mcpServers":{"a":{"command":"no-such-mcp-cmd-12709"}}}}}' >"$T/reg-bad.json"

run_e2e() {
    T3_PE_PLUGIN_PROFILES="$T/plugin.mjs" T3_PE_AGY="$T/agy.sh" T3_PE_CODEX="$T/codex.sh" \
        T3_PE_CODEX_REGISTRY="${REG:-$T/reg-ok.json}" bash "$E2E" "$@" 2>&1
}

out="$(run_e2e)"; rc=$?
expect_eq "clean profiles pass" "$rc" 0
expect_has "clean run reports every harness" "$out" "PASS antigravity_creative"
expect_has "clean run reports codex" "$out" "PASS codex_creative_mcp"

out="$(STUB_AGY_MISSING=cook run_e2e)"; rc=$?
expect_eq "a missing Antigravity skill fails closed" "$rc" 1
expect_has "the missing skill is named" "$out" "FAIL antigravity_creative: rc=2 antigravity-profiles: profile 'creative': skillAllow names with no skill on disk: cook"
expect_has "other profiles still pass" "$out" "PASS antigravity_design"

out="$(STUB_CODEX_MISSING=higgsfield-generate run_e2e)"; rc=$?
expect_eq "a missing Codex skill fails closed" "$rc" 1
expect_has "the Codex skill is named" "$out" "required skill 'higgsfield-generate'"

out="$(STUB_VALIDATE_BAD=1 run_e2e)"; rc=$?
expect_eq "a broken Claude registry fails closed" "$rc" 1
expect_has "the Claude failure is labelled" "$out" "FAIL claude_registry"

out="$(REG="$T/reg-bad.json" run_e2e)"; rc=$?
expect_eq "an MCP command off PATH fails closed" "$rc" 1
expect_has "the MCP command is named" "$out" "FAIL codex_creative_mcp: MCP command not on PATH: no-such-mcp-cmd-12709"

out="$(run_e2e --quiet)"; rc=$?
expect_eq "--quiet passes" "$rc" 0
expect_eq "--quiet prints only the summary" "$out" "profile-e2e: 7 passed, 0 failed"

for lanes in "" codex antigravity; do
    out="$(run_e2e --lanes "$lanes")"; rc=$?
    expect_eq "--lanes '$lanes' passes" "$rc" 0
    want=claude_registry; [ -z "$lanes" ] || want="claude_registry $lanes"
    expect_eq "--lanes '$lanes' runs only the Claude check and those profiles" "$(printf '%s\n' "$out" | sed -nE 's/^PASS (claude_registry|codex|antigravity).*/\1/p' | uniq | paste -sd ' ' -)" "$want"
done
out="$(run_e2e --lanes)"; rc=$?
expect_eq "--lanes without a list is rc 2" "$rc" 2
out="$(run_e2e --lanes codxe)"; rc=$?
expect_eq "--lanes with an unknown name is rc 2" "$rc" 2

out="$(run_e2e --bogus)"; rc=$?
expect_eq "unknown flag is rc 2" "$rc" 2

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
