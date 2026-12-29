#!/usr/bin/env bash
# evidence: himmelctl update's provider-instances step refreshes the installed shared Codex skills for design and creative, and its dry run leaves the shared install untouched.
# not-shown: a real codex-profiles.sh refresh and a real T3 Code settings file, which the stub script and fixture stand in for
# mutate: scripts/t3/provider-instances.sh::codex_refreshed=1::+6
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || { echo "setup: provider-instances.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12821.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home/.codex/skills/himmel-roles" || { echo "setup: no fixture dirs"; exit 2; }
printf '{}\n' >"$w/settings.json"
setup() { echo "setup: $1"; exit 2; }
r="$w/repo"
mkdir -p "$r/scripts/himmelctl" || setup "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || setup "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || setup "fixture checkout: chokepoints.json"
cat >"$r/scripts/codex/codex-profiles.sh" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --list) echo design; echo creative ;;
  --purposes) echo '{}' ;;
  --instance) printf '{"launchArgs":""}\n' ;;
  --check) [ -e "$HOME/.codex/skills/himmel-roles/fresh" ] && { echo "OK codex_$3"; exit 0; }; echo "NOT OK codex_$3; installed; skill a differs"; exit 1 ;;
  --apply) printf 'refresh\n' >> "$HOME/.codex/skills/himmel-roles/fresh" ;;
esac
EOF
printf '#!/usr/bin/env bash\necho %s/x.json\n' "$w" >"$r/scripts/lanes/profile-settings.sh"
chmod +x "$r/scripts/lanes/profile-settings.sh"
git -C "$r" init -q || setup "fixture checkout: git init"

run() {
    env -i PATH="$PATH" HOME="$w/home" TMPDIR="$TMPDIR" T3_PI_PROFILES=alpha \
        bash "$r/scripts/t3/provider-instances.sh" "$1" --settings-file "$w/settings.json" 2>&1
}
fresh="$w/home/.codex/skills/himmel-roles/fresh"

echo "== dry run over stale shared skills"
out="$(run --dry-run)" || fail "the dry run exited non-zero"
printf '%s\n' "$out" | grep 'codex_'
[ ! -e "$fresh" ] || fail "the dry run refreshed the shared skills"
echo "== apply over the same shared install"
out="$(run --apply)" || fail "the apply run exited non-zero"
printf '%s\n' "$out" | grep -F 'refreshed shared Codex role skills'
[ "$(cat "$fresh")" = refresh ] || fail "the shared skills were not refreshed exactly once"
got="$(jq -c '[.providerInstances | keys[] | select(startswith("codex_"))]' "$w/settings.json")"
echo "instances: $got"
[ "$got" = '["codex_creative","codex_design"]' ] || fail "the refreshed skills did not give both roles an instance"
echo "EVIDENCE-CLAIM holds"
