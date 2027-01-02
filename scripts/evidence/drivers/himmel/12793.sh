#!/usr/bin/env bash
# evidence: antigravity worker and chief profiles apply cleanly with local gemini-prompting, and SKILL.md links the Gemini 4 model styles and native image-generator guides within the description cap.
# not-shown: live Antigravity thread invocations and macOS
# billed-exempt: runs antigravity-profiles.sh against a scratch home and checks local markdown; no model call is made
set -u

gen="$PWD/scripts/t3/antigravity-profiles.sh"
reg="$PWD/scripts/t3/antigravity-profiles.json"
gp_dir="$PWD/scripts/t3/agy-skills/skills/gemini-prompting"
skill="$gp_dir/SKILL.md"
g4ref="$gp_dir/references/gemini-4.md"
imgref="$gp_dir/references/antigravity-image-generator.md"

if [ ! -f "$imgref" ]; then
    echo "EVIDENCE-CLAIM fails: antigravity-image-generator reference is absent at this commit"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12793.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

mkdir -p "$w/sb/.claude/plugins" "$w/mp/.claude-plugin" "$w/t3" "$w/cache"
printf '{"name":"mp","plugins":[]}\n' > "$w/mp/.claude-plugin/marketplace.json"
printf '{"mp":{"installLocation":"%s/mp"}}\n' "$w" > "$w/sb/.claude/plugins/known_marketplaces.json"
plug_id="a$(printf '\100')mp"
jq -n --arg r "$w/plug/a" --arg k "$plug_id" '{version:2,plugins:{($k):[{scope:"user",installPath:$r,version:"1"}]}}' > "$w/sb/.claude/plugins/installed_plugins.json"
jq -n --arg k "$plug_id" --slurpfile reg "$reg" '{floor:[$k],base:[],profiles:([$reg[0].profiles | .worker, .chief | .fromProfiles[]] | map({key:.,value:{enable:[]}}) | from_entries),mcpCatalog:{"himmel-bus":{command:"npm",args:["--prefix","${HIMMEL_REPO}/marketplace/plugins/himmel-bus","run","--silent","start"]}}}' > "$w/pp.json"

for sk in $(jq -r '(.profiles.worker.skillAllow + .profiles.chief.skillAllow) | unique[]' "$reg"); do
    mkdir -p "$w/plug/a/skills/$sk"
    printf '# skill\n' > "$w/plug/a/skills/$sk/SKILL.md"
done

cat > "$w/backstop.sh" <<'STUB'
#!/usr/bin/env bash
for d in "${T3CODE_HOME:?}"/userdata/providers/antigravity/*/; do
  [ -d "$d" ] || continue
  mkdir -p "$d/config"
  printf '{"himmel-antigravity-backstop":{}}\n' > "$d/config/hooks.json"
done
STUB
chmod +x "$w/backstop.sh"

for prof in worker chief; do
    echo "1. apply profile $prof"
    out="$(HOME="$w/sb" T3CODE_HOME="$w/t3" HIMMEL_AGY_SKILL_CACHE="$w/cache" \
        T3_AP_REGISTRY="$reg" T3_AP_PLUGIN_PROFILES="$w/pp.json" T3_AP_BACKSTOP="$w/backstop.sh" \
        bash "$gen" --apply --profile "$prof" 2>&1)"
    rc=$?
    echo "   exit code: $rc"
    if [ "$rc" -ne 0 ]; then
        printf '   %s\n' "$out"
        bad="$bad apply-$prof-exit-$rc"
    fi
    sfile="$(find "$w/t3/userdata/providers/antigravity" -name skills.json 2>/dev/null | head -n 1)"
    has_gp=0
    if [ -n "$sfile" ]; then
        has_gp="$(jq '[.entries[].include_only[] | select(. == "gemini-prompting")] | length' "$sfile")"
        cnt="$(jq '[.entries[].include_only[]] | length' "$sfile")"
        echo "   resolved skills: $cnt, gemini-prompting entries: $has_gp"
        rm -rf "$w/t3/userdata"
    fi
    [ "${has_gp:-0}" -eq 1 ] || bad="$bad missing-gp-$prof"
done

echo "2. SKILL.md links, Gemini 4 model sections, and description cap"
grep -q 'references/antigravity-image-generator.md' "$skill" || bad="$bad unlinked-imgref"
for model in Carbon Neon Hydrogen; do
    grep -q "$model" "$g4ref" || bad="$bad missing-$model"
done
node "$PWD/scripts/lanes/skill-cost.mjs" --max-desc 120 --model-max-desc 250 "$skill" >/dev/null 2>&1
rc=$?
echo "   skill-cost exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad skill-cost-exit-$rc"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
