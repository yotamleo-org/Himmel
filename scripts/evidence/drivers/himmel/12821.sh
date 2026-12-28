#!/usr/bin/env bash
# evidence: himmelctl update's provider-instances step refreshes a stale installed codex_design and codex_creative home itself, and its dry run leaves both untouched.
# not-shown: a real codex-profiles.sh refresh and a real T3 Code settings file, which the stub script and fixture stand in for
# mutate: scripts/t3/provider-instances.sh::bash "$CODEX_SCRIPT" --apply --profile "$p" >&2
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree="$PWD"
[ -f "$tree/scripts/t3/provider-instances.sh" ] || { echo "setup: provider-instances.sh absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-12821.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/codex/design" "$w/codex/creative" || { echo "setup: no fixture dirs"; exit 2; }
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
  --instance) printf '{"homePath":"%s/%s","launchArgs":""}\n' "$CX_ROOT" "$2" ;;
  --check) [ -e "$CX_ROOT/$3/fresh" ] && { echo "OK codex_$3"; exit 0; }; echo "NOT OK codex_$3; skill a differs"; exit 1 ;;
  --apply) : >"$CX_ROOT/$3/fresh" ;;
esac
EOF
printf '#!/usr/bin/env bash\necho %s/x.json\n' "$w" >"$r/scripts/lanes/profile-settings.sh"
chmod +x "$r/scripts/lanes/profile-settings.sh"
git -C "$r" init -q || setup "fixture checkout: git init"

run() {
    env -i PATH="$PATH" HOME="$w/home" TMPDIR="$TMPDIR" CX_ROOT="$w/codex" T3_PI_PROFILES=alpha \
        bash "$r/scripts/t3/provider-instances.sh" "$1" --settings-file "$w/settings.json" 2>&1
}
fresh() { find "$w/codex" -name fresh | wc -l | tr -d ' '; }

echo "== dry run over two stale installed homes"
run --dry-run | grep 'codex_'
[ "$(fresh)" = 0 ] || fail "the dry run refreshed a home"
echo "== apply over the same homes"
out="$(run --apply)" || fail "the apply run exited non-zero"
printf '%s\n' "$out" | grep '^provider-instances: codex_'
[ "$(fresh)" = 2 ] || fail "the stale homes were not both refreshed"
got="$(jq -c '[.providerInstances | keys[] | select(startswith("codex_"))]' "$w/settings.json")"
echo "instances: $got"
[ "$got" = '["codex_creative","codex_design"]' ] || fail "the refreshed homes did not both get an instance"
echo "EVIDENCE-CLAIM holds"
