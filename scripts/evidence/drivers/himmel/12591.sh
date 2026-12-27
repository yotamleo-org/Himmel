#!/usr/bin/env bash
# evidence: provider-instances.sh gives every T3 claudeAgent instance of the ten Decision 2011 profiles CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000, leaves design and the built-in instance without it, and adds none under .context-defaults-off
# verify: fix
# mutate: scripts/t3/provider-instances.sh::case "$?" in 0) AC_ON=1 ;; 1) AC_ON=0 ;; esac
set -u
# not-shown: a live T3 thread compacting at 400000 (https://docs.claude.com/en/docs/claude-code/settings); the resolver is a stub, so the --settings files themselves are not read

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12591.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
export HIMMEL_TMP_ROOT="$w/disk"
mkdir -p "$HOME" "$w/on" "$w/off" || fail "fixture folders"
touch "$w/off/.context-defaults-off" || fail "fixture switch"

r="$w/repo"
mkdir -p "$r/scripts/himmelctl" || fail "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || fail "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || fail "fixture checkout: chokepoints.json"
cat > "$r/scripts/lanes/profile-settings.sh" <<'RES'
#!/usr/bin/env bash
[ "${2:-}" = --mcp-config ] && exit 0
echo "/stable/h1/$1.json"
RES
chmod +x "$r/scripts/lanes/profile-settings.sh" || fail "fixture resolver"
git -C "$r" init -q || fail "fixture checkout: git init"
pi_profiles="chief,worker-impl,worker-eval,worker-docs,worker-bus,worker-vm,worker-e2e,console-judge,lane-impl,lane-review,design"
apply() {
    env -i PATH="$PATH" HOME="$HOME" TMPDIR="$TMPDIR" HIMMEL_TMP_ROOT="$HIMMEL_TMP_ROOT" T3_PI_PROFILES="$pi_profiles" \
        HANDOVER_DIR="$1" bash "$r/scripts/t3/provider-instances.sh" --apply --settings-file "$2"
}
profiles="chief worker-impl worker-eval worker-docs worker-bus worker-vm worker-e2e console-judge lane-impl lane-review"
echo '{"providerInstances":{"claudeAgent":{"driver":"claudeAgent","enabled":true},"claudeAgent_chief":{"driver":"claudeAgent","enabled":true}}}' > "$w/on.json"
cp "$w/on.json" "$w/off.json" || fail "fixture settings"

win() { jq -r --arg id "$2" '[.providerInstances[$id].environment // [] | .[] | select(.name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW") | .value] | if length == 0 then "none" else join(",") end' "$1"; }

echo "1. context defaults on: apply"
apply "$w/on" "$w/on.json" > "$w/on.out" 2>&1 || { cat "$w/on.out"; fail "provider-instances.sh --apply refused"; }
bad=""
for p in $profiles; do
    got="$(win "$w/on.json" "claudeAgent_$p")"
    echo "   claudeAgent_$p: $got"
    [ "$got" = 400000 ] || bad="$bad $p"
done
echo "   claudeAgent_design: $(win "$w/on.json" claudeAgent_design), claudeAgent: $(win "$w/on.json" claudeAgent)"
[ "$(win "$w/on.json" claudeAgent_design)" = none ] || bad="$bad design"
[ "$(win "$w/on.json" claudeAgent)" = none ] || bad="$bad built-in"
[ -z "$bad" ] || fail "no 400000 window (or one where none belongs) for:$bad"

echo "2. .context-defaults-off: apply"
apply "$w/off" "$w/off.json" > "$w/off.out" 2>&1 || { cat "$w/off.out"; fail "provider-instances.sh --apply refused with the switch"; }
for p in $profiles design; do
    [ "$(win "$w/off.json" "claudeAgent_$p")" = none ] || bad="$bad $p"
done
echo "   instances with a window: $(jq '[.providerInstances[] | .environment // [] | .[] | select(.name == "CLAUDE_CODE_AUTO_COMPACT_WINDOW")] | length' "$w/off.json")"
[ -z "$bad" ] || fail ".context-defaults-off still wrote a window for:$bad"
echo "EVIDENCE-CLAIM holds"
