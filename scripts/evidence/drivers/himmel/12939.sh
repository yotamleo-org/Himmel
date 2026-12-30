#!/usr/bin/env bash
# evidence: ready-check item 4 accepts the same-model Claude floor only when the operator's policy.CR_FLOOR_FALLBACK is claude-only, a signed claude-floor row and artifact stand at the head and every non-Claude lane is quota-exhausted; an unset policy, a process-env value, an auth failure or a missing artifact each still refuse.
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::then .lanes[$m] = {s: $s, r: $r}
# not-shown: A live ready-check run against a real PR through gh (https://cli.github.com/), which the recorder cannot reach.
# shellcheck disable=SC2034,SC2154
set -u

src=scripts/handover/chief-kit/ready-check.sh
[ -f "$src" ] || { echo "EVIDENCE-CLAIM fails: ready-check.sh is absent"; exit 1; }
root=$PWD
# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: cannot load prim.sh"; exit 1; }
w=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$w"' EXIT

grep -q '^item4_floor_fallback() {' "$src" || { echo "EVIDENCE-CLAIM fails: ready-check.sh has no item4_floor_fallback"; exit 1; }
for fn in ledger_grep anchor_primary item4_floor_swap item4_floor_label item4_floor_fallback; do
    awk -v f="$fn" '$0 ~ "^" f "\\(\\) \\{" { on = 1 } on { print } on && /^\}/ { on = 0 }' "$src" >> "$w/fns.sh"
done

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_FLOOR_FALLBACK
export HIMMEL_POLICY_FOLLOWS_HOME=1 CR_FLOOR_KEY_DIR="$w/kdir"
mkdir -p "$w/home-on" "$w/home-off" "$w/repo" || exit 2
policy_dir() { HOME=$1 bash -c '. "$0" && _himmel_policy_dir' "$root/scripts/lib/load-dotenv.sh"; }
pd_on=$(policy_dir "$w/home-on")
pd_off=$(policy_dir "$w/home-off")
[ -n "$pd_on" ] && [ -n "$pd_off" ] || { echo "EVIDENCE-CLAIM fails: no policy dir resolver"; exit 1; }
mkdir -p "$pd_on" "$pd_off" || exit 2
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$pd_on/config.json"
printf '{"policy":{"CR_FLOOR_FALLBACK":""}}\n' > "$pd_off/config.json"
node "$root/scripts/cr/claude-floor.mjs" init-key >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: no floor signing key"; exit 1; }

cd "$w/repo" || exit 2
git init -q -b main . || exit 2
git config user.email t
git config user.name t
git commit -q --allow-empty -m base
git init -q --bare "$w/origin.git"
git remote add origin "$w/origin.git"
git push -q origin main 2>/dev/null
git fetch -q origin 2>/dev/null
git checkout -q -b feat/x
git commit -q --allow-empty -m head
head=$(git rev-parse HEAD)
base=$(git rev-parse refs/remotes/origin/main)
dh=$(git -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$head" | git hash-object --stdin)
mkdir -p .git/cr-floor
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s1","dispatch_id":"d1","findings":[]}\n' "$head" "$base" "$dh" > "$w/art.json"
printf '{"id":"d1","status":"completed","outcome":{"is_error":false,"session_id":"s1"}}\n' > "$w/reg.json"
node "$root/scripts/cr/claude-floor.mjs" sign "$w/art.json" "$w/reg.json" > .git/cr-floor/"$head".json || { echo "EVIDENCE-CLAIM fails: cannot sign the floor artifact"; exit 1; }
ledger=$(git rev-parse --path-format=absolute --git-path cr-critic-scores.jsonl)
common_dir=".git"
chief_kit="scripts/handover/chief-kit"
SELF_DIR="$root/$chief_kit"
_TIMEOUT_BIN=""
PR=1
mkdir -p "$w/handover" || exit 2
export HANDOVER_DIR="$w/handover" USER_SLUG=tester READY_CHECK_ANCHOR="$w/repo"
# shellcheck source=/dev/null
. "$w/fns.sh"

row() {
  if [ -n "${3:-}" ]; then
    CR_LEDGER="$ledger" bash "$root/scripts/cr/ledger-append.sh" avail --branch feat/x --head "$head" --model "$1" --status "$2" --reason "$3" >/dev/null
  else
    CR_LEDGER="$ledger" bash "$root/scripts/cr/ledger-append.sh" avail --branch feat/x --head "$head" --model "$1" --status "$2" >/dev/null
  fi
}
exhausted() { rm -f "$ledger"; row claude-floor ok; row codex unavailable quota-long; row gemini-api unavailable quota-5h; }
try() { HOME=$1 item4_floor_fallback "$ledger" "$head" feat/x >/dev/null 2>&1; }

bad=""
exhausted
try "$w/home-on" || bad="$bad operator-claude-only-refused"
[ "$item4_floor_note" = "codex(reason=quota-long), gemini-api(reason=quota-5h)" ] || bad="$bad exhausted-lanes-not-named"
echo "== operator claude-only, every lane exhausted: accepted (${item4_floor_note:-none})"

try "$w/home-off" && bad="$bad empty-policy-accepted"
echo "== empty policy: refused"

env_value="claude-only"
CR_FLOOR_FALLBACK=$env_value try "$w/home-off" && bad="$bad process-env-loosened"
echo "== process env claude-only over an empty operator policy: refused"

rm -f "$ledger"; row claude-floor ok; row codex unavailable quota-long; row gemini-api unavailable auth
try "$w/home-on" && bad="$bad auth-failure-accepted"
echo "== an auth failure on a non-Claude lane: refused"

rm -f "$ledger"; row claude-floor ok; row codex unavailable timeout
try "$w/home-on" && bad="$bad lone-timeout-lane-accepted"
echo "== a timed-out lane with no exhausted lane beside it: refused"

rm -f "$ledger"; row claude-floor ok
try "$w/home-on" && bad="$bad silent-panel-accepted"
echo "== a non-empty panel with no non-Claude row: refused"

exhausted
mv .git/cr-floor/"$head".json "$w/art.hold"
try "$w/home-on" && bad="$bad missing-provenance-accepted"
jq 'del(.stamp)' "$w/art.hold" > .git/cr-floor/"$head".json
try "$w/home-on" && bad="$bad unsigned-provenance-accepted"
echo "== a missing or unsigned floor artifact: refused"

exhausted
cp "$w/art.hold" .git/cr-floor/"$head".json
gone="$w/gone"
READY_CHECK_ANCHOR=$gone try "$w/home-on" && bad="$bad nostore"
case "${item4_floor_why:-}" in *"verdict store unreadable"*) ;; *) bad="$bad nostore-wrong-why(${item4_floor_why:-empty})" ;; esac
echo "== an unresolvable verdict store: refused"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
