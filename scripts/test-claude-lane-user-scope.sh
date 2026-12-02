#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FILTER="$ROOT/scripts/lib/user-scope-filter.cjs"
LIST="$ROOT/scripts/lib/approved-user-scope.json"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

WS="$(mktemp -d -t lane-user-scope.XXXXXX)" || exit 1
trap 'rm -rf "$WS"' EXIT
mkdir -p "$WS/handovers" || exit 1
HO="$(cd "$WS/handovers" && pwd)"
export HANDOVER_DIR="$HO"

KEPT=()
for x in cr-scores doc-freshness-advisory known-findings ledger-append orphan-check panel-first-pass pr-check-context pr-check-env write-verdicts; do
  KEPT+=("Bash(bash $ROOT/scripts/cr/$x.sh:*)")
done
KEPT+=(
  "Bash(bash $ROOT/scripts/cr/pr-check-step0.sh)"
  "Bash(bash $ROOT/scripts/handover/arm-resume.sh:*)"
  "Bash(bash $ROOT/scripts/hermes/dispatch-trusted.sh:*)"
  "Bash(node $ROOT/plugins/himmel-gh/lib/thread-resolve-action-cli.mjs:*)"
  "Bash(bash $ROOT/scripts/lib/qmd-bounded.sh query:*)"
  "Edit(/$ROOT/.claude/worktrees/**)"
  "Edit(/$HO/**)"
  "ListAgents"
  "SendMessage"
  "mcp__plugin_qmd_qmd__get"
  "mcp__plugin_qmd_qmd__multi_get"
  "mcp__plugin_qmd_qmd__query"
  "mcp__plugin_qmd_qmd__status"
)
REMOVED=(
  "Bash(gh api graphql:*)"
  "Bash(kill:*)"
  "Bash(qmd *)"
  "Bash(qmd:*)"
  "Bash(rtk *)"
  "Bash(gh pr comment:*)"
  "Bash(bash $ROOT/scripts/handover/chief-kit/go.sh:*)"
  "Bash(bash $ROOT/scripts/handover/chief-kit/go.sh --fix-main-red:*)"
  "Bash(bash scripts/quiet-run.sh * -- bash scripts/git/test-restore-to-head.sh)"
  "Bash(bash scripts/cr/clear-cr-marker.sh:*)"
  "Bash(bash scripts/cr/clear-review-marker.sh:*)"
  "Bash(bash scripts/cr/review-round.sh defer:*)"
  "Bash(bash scripts/handover/merge-on-green.sh:*)"
  "Bash(bash scripts/hermes/dispatch-trusted.sh:*)"
  "Bash(VBOXMANAGE_PATH=/usr/bin/VBoxManage bash scripts/vm/provenance-roundtrip.sh:*)"
)

node -e '
const [out, nk, ...rest] = process.argv.slice(1);
const kept = rest.slice(0, Number(nk)), removed = rest.slice(Number(nk));
const allow = [];
for (let i = 0; i < Math.max(kept.length, removed.length); i++) { if (removed[i]) allow.push(removed[i]); if (kept[i]) allow.push(kept[i]); }
require("fs").writeFileSync(out, JSON.stringify({ model: "operator-default", env: { ARMAUTOMERGE: "1", KEEP_ME: "yes" }, permissions: { allow } }));
' "$WS/user-settings.json" "${#KEPT[@]}" "${KEPT[@]}" "${REMOVED[@]}" || exit 1
WANT="$(printf '%s|' "${KEPT[@]}")"; WANT="${WANT%|}"

for lane in claude-codex claude-openrouter claude-deepseek; do
  end_re="^' \"\\\$1\" \"\\\$2\""
  body="$(sed -n "/^sanitize_settings()/,/$end_re/p" "$HERE/$lane"; echo '}')"
  if [ -z "$body" ]; then fail "$lane: sanitize_settings not found"; continue; fi
  out="$WS/$lane.json"
  export HERE REPO_ROOT="$ROOT"
  if ! ( eval "$body"; sanitize_settings "$WS/user-settings.json" "$out" ) > "$WS/$lane.log" 2>&1; then
    fail "$lane: sanitize_settings failed: $(cat "$WS/$lane.log")"; continue
  fi
  allow="$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(((j.permissions||{}).allow||[]).join("|"))' "$out")"
  if [ "$allow" = "$WANT" ]; then
    pass "$lane: exactly the approved allow rules reach the profile, none of the 15 removal targets"
  else
    fail "$lane: the profile allow list is '$allow'"
  fi
  if node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(!("ARMAUTOMERGE" in (j.env||{}))&&j.env.KEEP_ME==="yes"&&!("model" in j)?0:1)' "$out"; then
    pass "$lane: the auto-merge switch is dropped and the other env and model handling stay"
  else
    fail "$lane: env.ARMAUTOMERGE reached the profile or another key changed"
  fi
done

FIX="$WS/repo"
mkdir -p "$FIX/handovers" "$WS/home" "$WS/ho2" || exit 1
git init --quiet "$FIX" || exit 1
FIXR="$(cd "$FIX" && pwd)"; HO2="$(cd "$WS/ho2" && pwd)"
printf '{"permissions":{"allow":["Edit(/%s/handovers/**)","Edit(/%s/**)"]}}' "$FIXR" "$HO2" > "$WS/ho.json"
got="$(cd "$WS" && env -u HANDOVER_DIR HOME="$WS/home" node "$FILTER" check "$WS/ho.json" "$FIXR" --no-hooks)"
if printf '%s\n' "$got" | grep -qF "Edit(/$FIXR/handovers/**)" && printf '%s\n' "$got" | grep -qF "Edit(/$HO2/**)"; then
  pass "HANDOVER_DIR unset with an inline handovers/ dir: no handover-root rule is approved"
else
  fail "HANDOVER_DIR unset approved a handover-root rule: '$got'"
fi
got="$(cd "$WS" && HANDOVER_DIR="$HO2" HOME="$WS/home" node "$FILTER" check "$WS/ho.json" "$FIXR" --no-hooks)"
if [ "$got" = "allow	Edit(/$FIXR/handovers/**)" ]; then
  pass "HANDOVER_DIR set: its handover-root rule is approved, the inline one is not"
else
  fail "HANDOVER_DIR set: the filter printed '$got'"
fi

bad="$(node -e '
const l = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
const root = process.argv[2];
const removed = process.argv.slice(3).map((r) => r.split(root).join("<himmel-path>"));
const bad = l.allowRules.filter((r) => removed.includes(r)
  || /^Bash\((?:[A-Za-z_][A-Za-z0-9_]*=\S* )*(?:bash|node|sh|bun) (?!<himmel-path>\/)/.test(r)
  || /^Bash\((qmd|kill|rtk|gh api graphql)\b/.test(r));
console.log(bad.join("|"));
' "$LIST" "$ROOT" "${REMOVED[@]}" 2>&1)"
if [ -z "$bad" ]; then
  pass "the approved list holds no removal target, relative script rule or bare qmd/kill/rtk/GraphQL rule"
else
  fail "the approved list holds: $bad"
fi

[ "$FAILS" -eq 0 ] || { echo "FAILED: $FAILS"; exit 1; }
echo "all passed"
