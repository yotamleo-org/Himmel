#!/usr/bin/env bash
# Promise: the two Claude reviewer rows name opus, and main's model list decides which Opus that is; a newer default reaches both with no other edit, and a branch cannot pick its own reviewer.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 1
pass=0 fail=0
is() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else printf 'FAIL %s: got [%s], want [%s]\n' "$1" "$2" "$3"; fail=$((fail + 1)); fi; }

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir critic-model-test)" || exit 1
trap 'rm -rf "$tmp"' EXIT
T="$tmp/tree"
LIST="$T/$(node "$ROOT/scripts/lib/supported-models.cjs" path)" || exit 1
mkdir -p "$T/scripts" "$tmp/home" || exit 1
cp -R "$ROOT/scripts/cr" "$ROOT/scripts/lib" "$ROOT/scripts/handover" "$ROOT/scripts/models" "$ROOT/scripts/guardrails" "$T/scripts/" || exit 1
export HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1
git_t() { git -C "$T" -c user.name=t -c user.email=t@example.invalid "$@"; }
model() { bash "$T/scripts/cr/critic-model.sh" "$1" 2>/dev/null; }
newer() {
  jq --arg new "$1" '
    .family_defaults.opus as $old
    | (.models[] | select(.id == $old)) as $row
    | (.models[] | select(.id == $old) | .status) = "selectable"
    | ($new | sub("claude-opus-"; "") | sub("-"; ".")) as $version
    | .models += [$row + {id: $new, version: $version, status: "current", provider_slugs: {openrouter: ("anthropic/claude-opus-" + $version)}}]
    | .family_defaults.opus = $new' "$LIST" > "$tmp/list.json" && cp "$tmp/list.json" "$LIST"
}

ROWS="$T/scripts/handover/critics.json"
is "both Claude rows name the short name" "$(jq -r '[.claude_floor.model, (.standby[] | select(.slug == "claude-pair") | .model)] | join(" ")' "$ROWS")" "opus opus"
is "another reviewer's model stays as it is" "$(model gpt-6.2-sol)" gpt-6.2-sol
is "an exact Claude version stays as it is" "$(model claude-opus-5-5)" claude-opus-5-5

newer claude-opus-8-8 || exit 1
is "without a main the checkout's list answers" "$(model opus)" claude-opus-8-8
{ git_t init -q -b main && git_t add -A && git_t commit -q -m list && git_t checkout -q -b change; } || exit 1
newer claude-opus-9-9 || exit 1
git_t commit -q -a -m newer || exit 1
is "a branch does not pick its own reviewer" "$(model opus)" claude-opus-8-8

cat > "$tmp/critic" <<'SH'
#!/usr/bin/env bash
slug="" model=""
while [ "$#" -gt 0 ]; do
  case "$1" in --slug) slug="$2" ;; --model) model="$2" ;; esac
  shift
done
cat > /dev/null
[ "$slug" = claude ] || { echo "Error: Usage limit reached for the past 5 hours" >&2; exit 1; }
echo "started $model" >&2
printf '%s\n' "$model" > "$MODEL_SEEN"
printf '# %s First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$slug"
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/alert"
chmod +x "$tmp/critic" "$tmp/alert"
floor() {
  : > "$tmp/seen"; : > "$tmp/ledger"
  cd "$T" || return 1
  printf '%s\n' 'diff --git a/a.sh b/a.sh' '--- a/a.sh' '+++ b/a.sh' '@@ -1 +1 @@' '-a' '+b' |
    MODEL_SEEN="$tmp/seen" CRITICS_BASE_JSON="$ROWS" CRITICS_LOCAL_JSON="$tmp/none.json" CRITIC_PANEL_TIERS=paid CR_TRIVIALITY_OVERRIDE=full \
      CRITIC_FIRST_PASS="$tmp/critic" CR_CRITIC_ALERT_CMD="$tmp/alert" BRIDGE_ROOT="$tmp/bridge" CR_LEDGER="$tmp/ledger" \
      bash "$T/scripts/cr/critic-panel.sh" > "$tmp/out" 2> "$tmp/err"
  [ -s "$tmp/seen" ] || tail -n 4 "$tmp/err" >&2
  printf '%s %s' "$(cat "$tmp/seen")" "$(sed -n 's/.*panel-availability: claude ok responding-model(\(.*\)).*/\1/p' "$tmp/err")"
}
pair() {
  node -e '
    const P = require(process.argv[1]), reg = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
    const ctx = P.context({ root: ".", branch: "b", head: "h", slotJson: null, baseRegistry: reg, families: [], originUrl: "" });
    console.log(P.dispatch(ctx, "claude-pair", reg).attempts[0].model);' "$T/scripts/cr/critic-pair.cjs" "$ROWS" 2>&1 | grep -v '^ *at '
}
is "the floor review starts and records main's Opus" "$(floor)" "claude-opus-8-8 claude-opus-8-8"
is "the pair record names main's Opus" "$(pair)" claude-opus-8-8
{ git_t checkout -q main && git_t merge -q change; } || exit 1
is "once it is on main the floor review starts and records the newer Opus" "$(floor)" "claude-opus-9-9 claude-opus-9-9"
printf '%s\n' '{"panel":[{"slug":"claude","model":"opus","provider":"claude-subscription","route_provider":"claude-subscription","tier":"paid","mode":"hard"}]}' > "$tmp/own.json"
is "a user's own Claude row with the short name starts and records the same Opus" "$(ROWS="$tmp/own.json" floor)" "claude-opus-9-9 claude-opus-9-9"
printf '%s\n' '{"panel":[{"slug":"claude","model":"opus","provider":"claude-subscription","effort":"medium","mode":"hard"}]}' > "$tmp/seeded.json"
check_seeded() {
  : > "$tmp/seen"
  MODEL_SEEN="$tmp/seen" CRITICS_BASE_JSON="$tmp/seeded.json" CRITICS_LOCAL_JSON="$tmp/none.json" CRITIC_FIRST_PASS="$tmp/critic" \
    bash "$T/scripts/cr/critic-panel.sh" --check --all-tiers < /dev/null 2> /dev/null | grep '^row claude: '
  cat "$tmp/seen"
}
is "the panel's check asks for the same Opus in the row that setup writes without Node" "$(check_seeded | tr '\n' ' ')" "row claude: ok claude-opus-9-9 "
is "once it is on main the pair record names the newer Opus" "$(pair)" claude-opus-9-9

git_t rm -q --cached "$LIST" && git_t commit -q -m gone || exit 1
is "a main without a readable list gives no answer, the checkout's list does not step in" "$(model opus)" ""
is "then no floor review starts" "$(floor)" " "
is "the panel still says that the floor was not available" "$(grep -c '^panel-availability: claude unavailable (critic-skipped)' "$tmp/err")" 1
is "and the ledger holds both reviewers as unavailable" "$(jq -rs '[.[] | select(.kind == "avail") | .model + " " + .status] | unique | join(", ")' "$tmp/ledger")" "claude unavailable, codex unavailable"
is "then a user's own Claude row does not start either" "$(ROWS="$tmp/own.json" floor)" " "
is "then there is no pair record" "$(pair | grep -c 'names no model for opus')" 1

printf 'broken\n' > "$T/.git/refs/heads/main"
is "a main that git cannot read gives no answer either" "$(model opus)" ""

rm -f "$T/.git/refs/heads/main" "$T/.git/logs/refs/heads/main"
git_t update-ref refs/heads/main/topic change || exit 1
is "a branch below main is no main, the checkout's list answers" "$(model opus)" claude-opus-9-9

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
