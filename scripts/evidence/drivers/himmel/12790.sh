#!/usr/bin/env bash
# evidence: provider-instances.sh refreshes stale Claude, Codex and Antigravity design labels from each registry's --purposes, antigravity worker allows 16 skills including the Minerva set, and profiles.design resets to standard/200000.
# not-shown: the skill-listing fraction of UI profiles (needs an installed plugin set; pinned by scripts/lanes/tests/skill-listing.test.mjs)
# not-shown: the live Antigravity and Codex skill listings (need the post-merge apply on a signed-in station)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
pp=scripts/lanes/plugin-profiles.mjs
w="$(mktemp -d "${TMPDIR:?}/ev-profiles.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home/.himmel" "$w/t3/userdata" || fail "no scratch home"

echo "1. purposes of the design profile, per registry"
p_claude="$(node "$pp" --purposes 2>/dev/null | jq -r '.design // empty')"
p_agy="$(bash scripts/t3/antigravity-profiles.sh --purposes 2>/dev/null | jq -r '.design // empty' 2>/dev/null)"
p_codex="$(bash scripts/codex/codex-profiles.sh --purposes 2>/dev/null | jq -r '.design // empty' 2>/dev/null)"
echo "   claude: ${p_claude:-none}"
echo "   antigravity: ${p_agy:-none}"
echo "   codex: ${p_codex:-none}"

cat > "$w/resolver.sh" <<'STUB'
#!/usr/bin/env bash
[ "${2:-}" = --mcp-config ] && exit 0
echo "/stable/h1/$1.json"
STUB
for h in antigravity:scripts/t3/antigravity-profiles.sh codex:scripts/codex/codex-profiles.sh; do
    name="${h%%:*}" real="$repo/${h#*:}"
    cat > "$w/$name.sh" <<STUB
#!/usr/bin/env bash
case "\$1" in
  --list) echo design ;;
  --check) echo "OK ${name}_\$3" ;;
  --instance) echo '{"homePath":"/h/design","launchArgs":"-c x=1"}' ;;
  --purposes) exec bash "$real" --purposes ;;
  *) exit 2 ;;
esac
STUB
done
chmod +x "$w/resolver.sh" "$w/antigravity.sh" "$w/codex.sh"
settings="$w/t3/userdata/settings.json"
cat > "$settings" <<'JSON'
{"providerInstances":{"claudeAgent_design":{"driver":"claudeAgent","displayName":"Claude (design)","enabled":true,"config":{"launchArgs":"--settings /stable/h1/design.json"}},"antigravity_design":{"driver":"antigravity","displayName":"Antigravity (design)","enabled":true},"codex_design":{"driver":"codex","displayName":"Codex (design)","enabled":true,"config":{"homePath":"/h/design","launchArgs":"-c x=1"}}}}
JSON

echo "2. provider-instances.sh --apply on a sandbox settings file holding the old labels (home checks stubbed)"
HOME="$w/home" T3_PI_RESOLVER="$w/resolver.sh" T3_PI_PROFILES=design T3_PI_AGY_PROFILES="$w/antigravity.sh" \
    T3_PI_CODEX_PROFILES="$w/codex.sh" bash scripts/t3/provider-instances.sh --apply --settings-file "$settings" >"$w/apply.log" 2>&1
rc=$?
echo "   exit code: $rc"
bad=""
[ "$rc" -eq 0 ] || bad="$bad apply-exit-$rc"
for row in "claudeAgent_design|Claude|$p_claude" "antigravity_design|Antigravity|$p_agy" "codex_design|Codex|$p_codex"; do
    id="${row%%|*}" rest="${row#*|}"
    label="${rest%%|*}" purpose="${rest#*|}"
    got="$(jq -r --arg id "$id" '.providerInstances[$id].displayName' "$settings")"
    echo "   $id: $got"
    [ -n "$purpose" ] && [ "$got" = "$label (design — $purpose)" ] || bad="$bad $id-label"
done

echo "3. antigravity worker skillAllow"
n="$(jq -r '.profiles.worker.skillAllow | length' scripts/t3/antigravity-profiles.json)"
missing="$(jq -r '["minerva","effort-assess","ticket-standard","grilling","brainstorming","writing-plans"] - .profiles.worker.skillAllow | join(" ")' scripts/t3/antigravity-profiles.json)"
echo "   names: $n, missing from the Minerva set: ${missing:-none}"
[ "$n" = 16 ] && [ -z "$missing" ] || bad="$bad worker-skills"

echo "4. design context and T3 effective limits"
ctx="$(HIMMEL_CONFIG_DIR="$w/home/.himmel" node "$pp" design --context 2>/dev/null | jq -c '{contextMode, autocompact}')"
echo "   design --context: ${ctx:-none}"
[ "$ctx" = '{"contextMode":"standard","autocompact":200000}' ] || bad="$bad design-context"
lim="$(HIMMEL_CONFIG_DIR="$w/home/.himmel" node "$pp" --t3-effective-limits 2>/dev/null | jq -c '[.t3RoleLimits.design, .profiles.design.autocompact]' 2>/dev/null)"
echo "   --t3-effective-limits [t3RoleLimits.design, profiles.design.autocompact]: ${lim:-none}"
[ "$lim" = '[200000,200000]' ] || bad="$bad effective-limits"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
