#!/usr/bin/env bash
# test-luna-index-hygiene.sh — hermetic scratch vault and QMD config,
# including the shared matcher for the forthcoming curated fork mode.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/luna/luna-index-hygiene.sh"
PASS=0; FAIL=0; SKIP=0
W="$(mktemp -d -t luna-index-hygiene.XXXXXX)" || exit 1; trap 'rm -rf "$W"' EXIT

export HOME="$W/home" XDG_CACHE_HOME="$W/home/.cache" XDG_CONFIG_HOME="$W/home/.config"
mkdir -p "$HOME"
unset INDEX_PATH QMD_MAINTENANCE_MARKER QMD_CONFIG_DIR INDEX_NAME LUNA_HYGIENE_LIVE
touch "$W/maintenance.marker"
hygiene() { QMD_MAINTENANCE_MARKER="$W/maintenance.marker" bash "$SUT" "$@"; }

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

write_cfg() {
  cat > "$1" <<EOF
collections:
  himmel:
    path: /srv/himmel
    pattern: "**/*.md"
    ignore:
      - "graphify-out/**"
      - "**/fixtures/**"
  luna:
    path: $2
    pattern: "**/*.md"
  ggs-local:
    path: /srv/ggs-local
    pattern: "**/*.md"
models:
  embed: hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf
EOF
}

make_vault() {
  mkdir -p "$1/60-Maps/graph" "$1/graphify-out/d" "$1/notes"
  echo "# x" > "$1/60-Maps/graph/x.md"
  echo "# r" > "$1/graphify-out/d/GRAPH_REPORT.md"
  echo "# n" > "$1/notes/n.md"
}

REAL_CORPUS="$REPO/scripts/qmd/qmd-collection-corpus.json"
unset LUNA_HYGIENE_CORPUS

V="$W/v1"; make_vault "$V"; CFG="$W/c1.yml"; write_cfg "$CFG" "$V"
cp "$CFG" "$W/c1.orig"
QMD_MAINTENANCE_MARKER="$W/absent-marker" bash "$SUT" --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "apply without a fence refuses" 2 "$?"
check "unfenced apply leaves config untouched" 0 "$(cmp -s "$CFG" "$W/c1.orig" && echo 0 || echo 1)"
mkdir -p "$W/other-store"; touch "$W/other-store/.maintenance.marker"
QMD_MAINTENANCE_MARKER="$W/absent-marker" INDEX_PATH="$W/other-store/index.sqlite" bash "$SUT" --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "an unrelated adjacent marker is not a family fence" 2 "$?"
check "unrelated marker leaves config unchanged" 0 "$(cmp -s "$CFG" "$W/c1.orig" && echo 0 || echo 1)"


hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" >/dev/null 2>&1
check "dry-run exits 0" 0 "$?"
check "dry-run leaves the qmd config untouched" 0 "$(cmp -s "$CFG" "$W/c1.orig" && echo 0 || echo 1)"
check "dry-run adds no .graphifyignore" 0 "$([ ! -e "$V/.graphifyignore" ] && echo 0 || echo 1)"

hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
luna_ign="$(awk '/^  luna:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/^    [^ ]/{ig=($0=="    ignore:")} f&&ig&&/^      - /{print $2}' "$CFG" | tr '\n' ' ')"
check "luna gains generated-output ignores" \
  '"graphify-out/**" "60-Maps/graph/**" ' "$luna_ign"
check "no archive registration" 0 "$(grep -c '^  luna-archive:' "$CFG")"
check "curated mode is persisted" 1 "$(grep -c '^    membership_mode: luna-curated$' "$CFG")"
check "adopter allow prefix is persisted" 1 "$(grep -c '      - "handovers/acme/widget/specs/"' "$CFG")"
him_ign="$(awk '/^  himmel:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/^    [^ ]/{ig=($0=="    ignore:")} f&&ig&&/^      - /{print $2}' "$CFG" | tr '\n' ' ')"
check "himmel's own ignore list is untouched" '"graphify-out/**" "**/fixtures/**" ' "$him_ign"
check "other collections and models survive" 3 "$(grep -c -E '^  (ggs-local|himmel):$|^models:$' "$CFG")"
check "no archive sits before models" "models:" \
  "$(grep -E '^  luna-archive:$|^models:$' "$CFG" | tr -d ' ' | paste -sd'|' -)"
cp "$CFG" "$W/c1.once"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "a second apply succeeds" 0 "$?"
check "a second apply is a no-op" 0 "$(cmp -s "$CFG" "$W/c1.once" && echo 0 || echo 1)"

V="$W/v1b"; make_vault "$V"; CFG="$W/c1b.yml"; write_cfg "$CFG" "$V"
awk '/^models:/{print "settings:"; print "  keep: 1"} {print}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "other sections are preserved" "collections:|settings:|models:" \
  "$(grep -E '^collections:$|^  luna-archive:$|^models:$|^settings:$' "$CFG" | tr -d ' ' | paste -sd'|' -)"

V="$W/v2"; make_vault "$V"; CFG="$W/c2.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      - \"Clippings/_raw/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
luna_ign="$(awk '/^  luna:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/^    [^ ]/{ig=($0=="    ignore:")} f&&ig&&/^      - /{print $2}' "$CFG" | tr '\n' ' ')"
check "existing luna ignore entry kept, new ones appended" \
  '"Clippings/_raw/**" "graphify-out/**" "60-Maps/graph/**" ' "$luna_ign"

printf 'collections:\n  other:\n    path: /x\n' > "$W/c3.yml"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$W/c3.yml" --apply >/dev/null 2>&1
check "missing collection exits nonzero" 3 "$?"

V="$W/v4"; make_vault "$V"; CFG="$W/c4.yml"; write_cfg "$CFG" "$V"
printf '# keep me\nsessions/\n' > "$V/.graphifyignore"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check ".graphifyignore keeps its lines and gains the four exclusions" \
  "# keep me|sessions/|60-Maps/graph/|graphify-out/|handovers/**/archive/|sessions/_archive/" "$(paste -sd'|' "$V/.graphifyignore")"
cp "$V/.graphifyignore" "$W/gi.once"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check ".graphifyignore second apply is a no-op" 0 "$(cmp -s "$V/.graphifyignore" "$W/gi.once" && echo 0 || echo 1)"

V="$W/v5"; make_vault "$V"; CFG="$W/c5.yml"; write_cfg "$CFG" "$V"; OFF="$W/off"
touch -t 202001010000 "$V/graphify-out/d/GRAPH_REPORT.md" || exit 1
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$OFF" >/dev/null 2>&1
check "offload dry-run leaves graphify-out in place" 0 "$([ -d "$V/graphify-out" ] && echo 0 || echo 1)"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$OFF" --apply >/dev/null 2>&1
check "offload moves graphify-out out of the vault" 1 "$([ -e "$V/graphify-out" ] && echo 0 || echo 1)"
check "the report is under graphify-snapshots" 1 "$(find "$OFF/graphify-snapshots" -name GRAPH_REPORT.md 2>/dev/null | wc -l | tr -d ' ')"

V="$W/v6"; make_vault "$V"; CFG="$W/c6.yml"; write_cfg "$CFG" "$V"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$W/off6" --apply >/dev/null 2>&1
check "a graphify-out written within 24h is not moved (a writer may target it)" 0 "$([ -f "$V/graphify-out/d/GRAPH_REPORT.md" ] && echo 0 || echo 1)"

V="$W/v7"; make_vault "$V"; CFG="$W/c7.yml"; write_cfg "$CFG" "$V"
touch -t 202001010000 "$V/graphify-out/d/GRAPH_REPORT.md" || exit 1; mkdir "$V/graphify-out/.promote.lock" || exit 1
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$W/off7" --apply >/dev/null 2>&1
check "a held promote lock blocks the offload" 0 "$([ -d "$V/graphify-out/.promote.lock" ] && echo 0 || echo 1)"

V="$W/v10"; make_vault "$V"; CFG="$W/c10.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "    - \"Clippings/_raw/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
cp "$CFG" "$W/c10.orig"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "a four-space ignore list exits 4" 4 "$?"
check "and the config is left as it was" 0 "$(cmp -s "$CFG" "$W/c10.orig" && echo 0 || echo 1)"

V="$W/v11"; make_vault "$V"; CFG="$W/c11.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "    # kept"; print ""; print "    - \"Clippings/_raw/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
cp "$CFG" "$W/c11.orig"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "a four-space list behind a comment and a blank line is refused too" 4 "$?"
check "and that config is left as it was" 0 "$(cmp -s "$CFG" "$W/c11.orig" && echo 0 || echo 1)"

V="$W/v12"; make_vault "$V"; CFG="$W/c12.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      # kept"; print "      - \"Clippings/_raw/**\""; print "      - \"graphify-out/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
luna_ign="$(awk '/^  luna:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/^    [^ ]/{ig=($0=="    ignore:")} f&&ig&&/^      - /{print $2}' "$CFG" | tr '\n' ' ')"
check "a comment inside a six-space list: no duplicate, new entries after the last item" \
  '"Clippings/_raw/**" "graphify-out/**" "60-Maps/graph/**" ' "$luna_ign"

if command -v timeout >/dev/null 2>&1; then
  QMD_MAINTENANCE_MARKER="$W/maintenance.marker" timeout 5 bash "$SUT" --handover-slug acme/widget --vault >/dev/null 2>&1 # gnu-ok: this hang-guard row skips when timeout is absent
  check "an option with no value exits 2 instead of looping" 2 "$?"
else
  SKIP=$((SKIP+1)); echo "skip - no timeout(1): the option-without-value row"
fi

if [ "$(id -u)" -eq 0 ]; then
  SKIP=$((SKIP+1)); echo "skip - running as root: permission rows"
else
  V="$W/v8"; make_vault "$V"; CFG="$W/c8.yml"; write_cfg "$CFG" "$V"
  : > "$V/.graphifyignore"; chmod 444 "$V/.graphifyignore"
  hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
  check "an unwritable .graphifyignore fails the run" 1 "$?"
  chmod 644 "$V/.graphifyignore"

  V="$W/v9"; make_vault "$V"; CFG="$W/c9.yml"; write_cfg "$CFG" "$V"
  chmod 000 "$V/graphify-out/d"
  err9="$(hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$W/off9" --apply 2>&1 >/dev/null)"
  chmod 755 "$V/graphify-out/d"
  check "an unreadable subtree blocks the offload" 0 "$([ -d "$V/graphify-out" ] && echo 0 || echo 1)"
  check "and it says it could not scan" 0 "$(grep -q 'could not scan' <<<"$err9" && echo 0 || echo 1)"
fi

V="$W/v13"; make_vault "$V"; CFG="$W/c13.yml"; write_cfg "$CFG" "$V"
mkdir -p "$V/graphify-out/inner" || exit 1
touch -t 202001010000 "$V/graphify-out/inner" "$V/graphify-out/d/GRAPH_REPORT.md" || exit 1
cp "$CFG" "$W/c13.orig"
nested_gi() { [ -d "$V/graphify-out/graphify-snapshots" ] || [ -d "$V/graphify-out/inner/graphify-snapshots" ] \
  || [ -d "$V/graphify-out/new" ] || [ -d "$V/graphify-out/inner/new" ]; }
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$V/graphify-out/inner" --apply >/dev/null 2>&1
check "an offload root inside graphify-out exits 2" 2 "$?"
check "and nothing is created inside graphify-out" 1 "$(nested_gi && echo 0 || echo 1)"
check "and the qmd config is untouched (refused before any write)" 0 "$(cmp -s "$CFG" "$W/c13.orig" && echo 0 || echo 1)"
check "and .graphifyignore is not written" 1 "$([ -e "$V/.graphifyignore" ] && echo 0 || echo 1)"

(cd "$V" && hygiene --handover-slug acme/widget --vault . --qmd-config "$CFG" --offload-root graphify-out/new --apply >/dev/null 2>&1)
check "a not-yet-existing relative root inside graphify-out exits 2" 2 "$?"
check "and nothing is created for it" 1 "$(nested_gi && echo 0 || echo 1)"

hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$V/graphify-out/../graphify-out/inner/new" --apply >/dev/null 2>&1
check "a non-canonical not-yet-existing root inside graphify-out exits 2" 2 "$?"
check "and nothing is created for it either" 1 "$(nested_gi && echo 0 || echo 1)"

ln -s "$V/graphify-out/inner" "$W/link13" || exit 1
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --offload-root "$W/link13/new" --apply >/dev/null 2>&1
check "a not-yet-existing root under a symlink into graphify-out exits 2" 2 "$?"
check "and nothing is created through the symlink" 1 "$(nested_gi && echo 0 || echo 1)"
check "and graphify-out still holds its files" 0 "$([ -f "$V/graphify-out/d/GRAPH_REPORT.md" ] && echo 0 || echo 1)"

gated_query() {
  mkdir -p "$W/stub" "$W/glm" "$W/nobun" "$W/gcache"
  printf '#!/usr/bin/env bash\necho STUB-QMD\n' > "$W/stub/qmd"; chmod +x "$W/stub/qmd"
  env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL -u INDEX_PATH \
    QMD_CONFIG_DIR="$1" XDG_CACHE_HOME="$W/gcache" BUN_INSTALL="$W/nobun" CLAUDE_GLM_CONFIG_DIR="$W/glm" \
    QMD_OPENAI_API_KEY=k QMD_VOCAB_EXPAND=0 PATH="$W/stub:$PATH" \
    bash "$REPO/scripts/lib/qmd-bounded.sh" query -c luna x 2>&1
}

V="$W/g1"; make_vault "$V"; G="$W/g1c"; mkdir -p "$G"; write_cfg "$G/index.yml" "$V"
sed 's|^  embed: .*|  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1|' "$G/index.yml" > "$G/n.yml" && mv "$G/n.yml" "$G/index.yml"
cp "$G/index.yml" "$G/index.orig"
out="$(gated_query "$G")"; rc=$?
check "control: the scratch remote-model config passes the egress gate before the hygiene step" "0|stub-reached" "$rc|$(grep -q '^STUB-QMD$' <<<"$out" && echo stub-reached || echo refused)"

hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$G/index.yml" --apply >/dev/null 2>&1; hrc=$?
check "--apply on the shipped corpus exits 0" 0 "$hrc"
check "does not register luna-archive" 0 "$(grep -c '^  luna-archive:$' "$G/index.yml")"
out="$(gated_query "$G")"; rc=$?
check "curated metadata does not change egress policy" "0|stub-reached" "$rc|$(grep -q '^STUB-QMD$' <<<"$out" && echo stub-reached || echo refused)"
check "existing mapping remains" "luna-personal" "$(python3 -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))["collections"]["luna-archive"]))' "$REAL_CORPUS")"

V="$W/existing"; make_vault "$V"; CFG="$W/existing.yml"; write_cfg "$CFG" "$V"
awk '/^models:/{print "  luna-archive:"; print "    path: /old/archive"; print "    pattern: \"**/*.md\""} {print}' "$CFG" >"$CFG.new"
mv "$CFG.new" "$CFG"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "existing archive registration remains untouched" "    path: /old/archive" "$(grep -A1 '^  luna-archive:$' "$CFG" | tail -1)"
V="$W/curated"; make_vault "$V"; CFG="$W/curated.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      - \"handovers/**\""; print "      - \"sessions/**\""; print "      - \"handovers/**/archive/**\""; print "      - \"Clippings/_raw/**\""; print "      - \"handovers/acme/widget/specs/private/**\""; f=0}' "$CFG" >"$CFG.new"
mv "$CFG.new" "$CFG"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "legacy handover and session ignores removed" 0 "$(grep -cE '      - "(handovers/\*|sessions/)' "$CFG")"
positive=(README.md notes/n.md Clippings/a.md handovers/acme/widget/specs/designs/a.md handovers/acme/widget/specs/plan/p.md handovers/acme/widget/specs/research/r.md handovers/acme/widget/specs/standing-rules.md)
negative=(handovers/acme/widget/specs/private/a.md handovers/acme/widget/specs/drafts/a.md handovers/acme/widget/specs/archive/a.md handovers/acme/other/specs/a.md handovers/acme/widget/log.md notes/sessions/n.md notes/handovers/n.md sessions/a.md Clippings/_raw/a.md notes/a.txt notes/.hidden.md)
for path in "${positive[@]}" "${negative[@]}"; do
  mkdir -p "$V/$(dirname "$path")"; touch "$V/$path"
done
ln -s "$V/README.md" "$V/link.md"
ln -s "$V/notes" "$V/link-dir"
helper="$REPO/scripts/lib/qmd-collection-files.py"
out="$(python3 -I "$helper" --config "$CFG" luna --scan | sort)"
check "exact curated membership of actual files" "$(printf '%s\n' "${positive[@]}" | sort)" "$out"
python3 -I "$helper" --config "$CFG" luna ../escape.md >/dev/null 2>&1
check "traversal refuses" 2 "$?"
awk '/curated_deny_prefixes:/{print; print "      - \"handovers/acme/widget/specs/private/\""; next} {print}' "$CFG" >"$CFG.new"
mv "$CFG.new" "$CFG"
cp "$CFG" "$CFG.before"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "custom persisted deny prefix requires reconciliation" 4 "$?"
check "custom persisted deny prefix stays intact" 0 "$(cmp -s "$CFG.before" "$CFG" && echo 0 || echo 1)"
mv "$V" "$V.gone"
python3 -I "$helper" --config "$CFG" luna --scan >/dev/null 2>&1
check "missing vault refuses" 2 "$?"

luna_ignores() { awk '/^  luna:/{f=1;next} f&&/^  [^ ]/{f=0} f&&/^    [^ ]/{ig=($0=="    ignore:")} f&&ig&&/^      - /{print $2}' "$1" | tr '\n' ' '; }
IO_ALL='"sessions/**" "handovers/**/archive/**" "handovers/**/verdicts/**" "handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md" '

V="$W/io1"; make_vault "$V"; CFG="$W/io1.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      - \"Clippings/_raw/**\""; print "      - \"sessions/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
cp "$CFG" "$W/io1.orig"
out="$(hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --dry-run 2>&1)"; rc=$?
check "--ignores-only --dry-run exits 0" 0 "$rc"
check "--dry-run writes nothing" 0 "$(cmp -s "$CFG" "$W/io1.orig" && echo 0 || echo 1)"
check "--dry-run prints the three missing lines, not the present one" \
  "+ handovers/**/archive/**|+ handovers/**/verdicts/**|+ handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md" \
  "$(sed -n 's/^luna-index-hygiene: + /+ /p' <<<"$out" | paste -sd'|' -)"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only >/dev/null 2>&1
check "--ignores-only without --apply writes nothing" 0 "$(cmp -s "$CFG" "$W/io1.orig" && echo 0 || echo 1)"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply --dry-run >/dev/null 2>&1
check "--dry-run wins over --apply" 0 "$(cmp -s "$CFG" "$W/io1.orig" && echo 0 || echo 1)"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply >/dev/null 2>&1
check "--ignores-only --apply exits 0" 0 "$?"
check "missing lines appended once, existing order kept" \
  '"Clippings/_raw/**" "sessions/**" "handovers/**/archive/**" "handovers/**/verdicts/**" "handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md" ' "$(luna_ignores "$CFG")"
check "no membership key written" 0 "$(grep -c -E 'membership_mode|curated_(allow|deny)_prefixes' "$CFG")"
check "the other collections are untouched" 0 "$(diff <(sed -n '/^  himmel:/,/^  luna:/p' "$W/io1.orig" | sed '$d') <(sed -n '/^  himmel:/,/^  luna:/p' "$CFG" | sed '$d') >/dev/null && echo 0 || echo 1)"
check "no .graphifyignore is written" 0 "$([ ! -e "$V/.graphifyignore" ] && echo 0 || echo 1)"
cp "$CFG" "$W/io1.once"
out="$(hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply 2>&1)"
check "a second run exits 0" 0 "$?"
check "a second run adds no line" 0 "$(grep -c '^luna-index-hygiene: + ' <<<"$out")"
check "a second run leaves the file byte-identical" 0 "$(cmp -s "$CFG" "$W/io1.once" && echo 0 || echo 1)"

V="$W/io2"; make_vault "$V"; CFG="$W/io2.yml"; write_cfg "$CFG" "$V"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply >/dev/null 2>&1
check "a collection with no ignore list gains all four lines" "$IO_ALL" "$(luna_ignores "$CFG")"
check "a review round leaves the search, a file that only names critics stays" "handovers/a/critic-round-1.md handovers/a/api-criticism-rules.md chats/a.md 50-Journal/b.md" \
  "$(python3 -I "$helper" --config "$CFG" luna handovers/a/x-critic-r2.md handovers/a/critic-round-1.md handovers/a/api-criticism-rules.md chats/a.md 50-Journal/b.md | paste -sd' ' -)"
check "and still no membership key" 0 "$(grep -c -E 'membership_mode|curated_(allow|deny)_prefixes' "$CFG")"

V="$W/io3"; make_vault "$V"; CFG="$W/io3.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      - \"handovers/**\""; print "      - \"Clippings/_raw/**\""; print "      - \"sessions/_archive/**\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply >/dev/null 2>&1
check "legacy-ignore removal does not run: legacy lines survive, new ones follow" \
  '"handovers/**" "Clippings/_raw/**" "sessions/_archive/**" "sessions/**" "handovers/**/archive/**" "handovers/**/verdicts/**" "handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md" ' "$(luna_ignores "$CFG")"
cp "$CFG" "$W/io3.ig"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1
check "the default run still removes legacy ignores when membership is written" 0 "$(grep -c -E '      - "(handovers/\*\*|sessions/_archive/\*\*)"$' "$CFG")"

V="$W/io6"; make_vault "$V"; CFG="$W/io6.yml"; write_cfg "$CFG" "$V"
awk '{print} /^  luna:/{f=1} f&&/pattern:/{print "    ignore:"; print "      - \"handovers/**/archive/**\" # local policy"; print "      - sessions/**\t# tab comment"; print "      - \"handovers/**/verdicts/** # Archive\""; f=0}' "$CFG" > "$CFG.n" && mv "$CFG.n" "$CFG"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply >/dev/null 2>&1
check "--apply with inline-comment lines exits 0" 0 "$?"
check "inline-comment lines are not duplicated" "1 1" "$(grep -c -F 'handovers/**/archive/**' "$CFG") $(grep -c -F 'sessions/**' "$CFG")"
check "a quoted glob holding a hash does not hide the real rule" 2 "$(grep -c -F 'handovers/**/verdicts/**' "$CFG")"
check "the missing line was added" 1 "$(grep -c -F 'handovers/**/*critic*-r{1,2,3,4,5,6,7,8,9}*.md' "$CFG")"

V="$W/io4"; make_vault "$V"; CFG="$W/io4.yml"; write_cfg "$CFG" "$V"
hygiene --vault "$V" --qmd-config "$CFG" --ignores-only --apply --offload-root "$W/io4off" >/dev/null 2>&1
check "--ignores-only with --offload-root exits 2" 2 "$?"

mkdir -p "$XDG_CONFIG_HOME/qmd"; V="$W/io5"; make_vault "$V"; LIVE="$XDG_CONFIG_HOME/qmd/index.yml"; write_cfg "$LIVE" "$V"
cp "$LIVE" "$W/io5.orig"
hygiene --vault "$V" --qmd-config "$LIVE" --ignores-only --apply >/dev/null 2>&1
check "the live config path is refused" 2 "$?"
check "and the live config is untouched" 0 "$(cmp -s "$LIVE" "$W/io5.orig" && echo 0 || echo 1)"
ln -s "$LIVE" "$W/io5.link"
hygiene --vault "$V" --qmd-config "$W/io5.link" --ignores-only --dry-run >/dev/null 2>&1
check "a symlink to the live config is refused too" 2 "$?"
LUNA_HYGIENE_LIVE=1 hygiene --vault "$V" --qmd-config "$LIVE" --ignores-only --dry-run >/dev/null 2>&1
check "LUNA_HYGIENE_LIVE=1 lifts the refusal (dry-run only here)" 0 "$?"
check "and the lifted dry-run still wrote nothing" 0 "$(cmp -s "$LIVE" "$W/io5.orig" && echo 0 || echo 1)"
hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$LIVE" >/dev/null 2>&1
check "the default run is not subject to the live-path refusal" 0 "$?"

hygiene --help >/dev/null 2>&1; check "--help exits 0" 0 "$?"
check "--help documents --ignores-only" 1 "$(hygiene --help 2>&1 | grep -c -e '--ignores-only is a station choice')"

echo "pass=$PASS fail=$FAIL skip=$SKIP"
[ "$FAIL" -eq 0 ]
