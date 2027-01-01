#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/eval/review-panel/test-disjoint-subject.sh - hermetic suite for run.sh --subject: the critic roster is vendor-disjoint from the substrate under test; no model call.
# Promise: --subject drops same-vendor critics from the default roster and an explicit same-vendor --critics exits 64; if either breaks, a vendor reviews its own substrate.
# shellcheck disable=SC2034,SC2153,SC2154  # state and helpers are shared through the sourced lib
set -u
# shellcheck source=test_review_panel_lib.sh
. "$(cd "$(dirname "$0")" && pwd)/test_review_panel_lib.sh"
. "$HERE/../lib/disjoint-graders.sh" || { echo "test-disjoint-subject: cannot load the library" >&2; exit 1; }
export CRITICS_LOCAL_JSON="$TMP/no-overlay.json"
unset CRITICS_JSON CRITICS_BASE_JSON CRITIC_PARALLEL STUB_PAR_LOG

python3 -c 'import json,sys
reg = json.load(open(sys.argv[1]))
codex = [r for r in reg["panel"] if r["slug"] == "codex"][0]
rows = [codex]
for slug, model, provider in (("claude", "claude-opus-5-5", "claude-api"), ("openai", "gpt-5.6-sol", "openai-api"), ("gemini", "gemini-3.1-flash-lite", "gemini-api")):
    r = dict(codex); r.update({"slug": slug, "model": model, "provider": provider, "route_provider": provider, "mode": "advisory"}); r.pop("max_budget_usd", None)
    if provider == "gemini-api": r["max_budget_usd"] = 1
    rows.append(r)
reg["panel"] = rows
json.dump(reg, open(sys.argv[2], "w"))' "$HERE/../../handover/critics.json" "$TMP/base-all.json" || { echo "test-disjoint-subject: cannot build the registry" >&2; exit 1; }

cat > "$TMP/stub-panel.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '# Critic Panel Review (1/1 critics responded)\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
EOF
cat > "$TMP/critic-first-pass.sh" <<'EOF'
#!/usr/bin/env bash
slug=""
while [ $# -gt 0 ]; do
  case "$1" in
    --slug) slug="$2"; shift 2 ;;
    *) shift ;;
  esac
done
python3 -c 'import json,sys
row=[r for r in json.load(open(sys.argv[1]))["panel"] if r["slug"]==sys.argv[2]][0]
print(json.dumps({"path": "hermes", "provider": row.get("route_provider") or row.get("provider"), "profile": "default", "effort": row.get("effort")}))' "$CRITICS_JSON" "$slug"
EOF
chmod +x "$TMP/stub-panel.sh"

sweep() {
  local name="$1"; shift
  CRITICS_BASE_JSON="$TMP/base-all.json" REVIEW_PANEL_CMD="$TMP/stub-panel.sh" REVIEW_PANEL_SCRATCH="$TMP/scratch" \
    bash "$RUN" --out "$TMP/out-$name" --fixtures "$FIX" --key "$KEY" --no-ledger --allow-claude-api --only case-01 "$@" >"$TMP/$name.txt" 2>&1
}
slugs() { python3 -c 'import json,sys; print(",".join(r["slug"] for r in json.load(open(sys.argv[1]))["panel"]))' "$1/critics.run.json" 2>&1; }

for s in claude codex antigravity grok copilot; do
  sweep "auto-$s" --subject "$s"; rc=$?
  sv="$(dg_vendor "$s")"
  clash=0
  for slug in $(slugs "$TMP/out-auto-$s" | tr ',' ' '); do
    m="$(python3 -c 'import json,sys; print([r for r in json.load(open(sys.argv[1]))["panel"] if r["slug"] == sys.argv[2]][0]["model"])' "$TMP/base-all.json" "$slug")"
    [ "$(dg_vendor "$m")" != "$sv" ] || clash=1
  done
  eq "default roster, subject $s: exit 0, no same-vendor critic kept" "$rc:$clash" "0:0"
done
eq "subject claude drops only the claude row" "$(slugs "$TMP/out-auto-claude")" "codex,openai,gemini"
eq "subject codex drops codex and the openai api row" "$(slugs "$TMP/out-auto-codex")" "claude,gemini"
eq "subject antigravity drops the gemini row" "$(slugs "$TMP/out-auto-antigravity")" "codex,claude,openai"
eq "subject grok keeps every row" "$(slugs "$TMP/out-auto-grok")" "codex,claude,openai,gemini"
has "a dropped critic is reported" "$(cat "$TMP/auto-claude.txt")" "dropping critic 'claude'"

sweep explicit-claude --subject claude --critics claude,gemini; rc=$?
eq "an explicit same-vendor critic exits 64" "$rc" "64"
has "the refusal names the critic" "$(cat "$TMP/explicit-claude.txt")" "critic 'claude' is the same vendor"
eq "the refusal makes no panel call" "$(find "$TMP/out-explicit-claude" -name 'case-*.md' 2>/dev/null | wc -l | tr -d ' ')" "0"
sweep explicit-gemini --subject antigravity --critics gemini; rc=$?
eq "an explicit gemini api critic for an antigravity subject exits 64" "$rc" "64"
sweep explicit-ok --subject claude --critics gemini,openai; rc=$?
eq "disjoint explicit critics run" "$rc:$(slugs "$TMP/out-explicit-ok")" "0:openai,gemini"
sweep explicit-two --subject claude --subject codex --critics codex; rc=$?
eq "a second subject is also checked" "$rc" "64"
sweep none-left --subject codex --critics codex,openai --tiers paid; rc=$?
eq "an explicit roster of the subject's own vendor exits 64" "$rc" "64"
sweep nosubject; rc=$?
[ "$rc" = 0 ] || sed 's/^/    nosubject: /' "$TMP/nosubject.txt"
eq "without --subject the roster is unchanged" "$rc:$(slugs "$TMP/out-nosubject")" "0:codex,claude,openai,gemini"

echo "test-disjoint-subject: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
