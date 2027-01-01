#!/usr/bin/env bash
set -uo pipefail
LIB="$(cd "$(dirname "$0")" && pwd)"
WORK=$(mktemp -d -t model-family.XXXXXX) || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.config/himmel" || exit 1
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key" || exit 1

node - "$LIB" <<'JS' || exit 1
const assert = require("node:assert/strict");
const dir = process.argv[2];
const { familyOf, sourceState, authors, mode, accepted, floorEligible, lanesOut, writerReview } = require(dir + "/model-family.cjs");
const { signLineage } = require(dir + "/../cr/ledger-amend-auth.js");
const names = [
  ["anthropic", "claude", "claude-floor", "claude-opus-5-5", " Opus[1m] ", "claude-opus-5[1m]", "sonnet", "haiku", "fable", "anthropic/claude-opus-5-5"],
  ["openai", "codex", "gpt-oss-120b", "openai/whatever", "o1", "o3", "o4"],
  ["google", "gemini", "gemini-api", "gemma", "google/whatever"],
  ["xai", "grok", "composer-2", "x-ai/whatever"],
  ["deepseek", "deepseek-r1"], ["alibaba", "qwen3"], ["zhipu", "glm-5"],
  ["moonshot", "kimi"], ["meta", "llama3"], ["mistral", "mistral-small"],
  [null, "pro1-model", "o1x", "claude-gpt-distill", "coderabbit", "default", "auto", ""],
];
for (const [family, ...models] of names) {
  for (const model of models) assert.equal(familyOf(model), family, model);
}
const branch = "feat/fixture";
const row = (model, family, source = "t3:one", kind_of = "model") =>
  signLineage({ kind: "lineage", branch, kind_of, family, model, source, actor: kind_of === "void" ? "chief" : "launcher" });
const gemini = row("gemini-4-neon", "google");
const restampedGemini = row(gemini.model, gemini.family);
const gpt = row("gpt-6.2-sol", "openai");
const unknown = row("auto", "unknown");
const voidGemini = row(gemini.model, gemini.family, gemini.source, "void");
const forgedVoid = { ...voidGemini, lineage_mac: "0".repeat(64) };
assert.deepEqual(authors([gemini, gpt], branch), { families: ["google", "openai"], unknown: [], unverified: false, ready: true });
assert.deepEqual(authors([gemini, unknown], branch).unknown, ["t3:one"]);
assert.equal(authors([gemini, unknown, restampedGemini], branch).ready, true);
assert.deepEqual(Object.keys(sourceState([gemini, voidGemini], branch)), []);
assert.deepEqual(authors([gemini, forgedVoid], branch), { families: ["google"], unknown: [], unverified: true, ready: false }, "M17");
assert.deepEqual(authors([gemini, forgedVoid, voidGemini, restampedGemini], branch).families, ["google"], "M18");
assert.deepEqual(authors([gemini, voidGemini, restampedGemini, voidGemini], branch).families, ["google"], "duplicate void cannot retire a later stamp");
assert.equal(floorEligible(["anthropic"]), true);
assert.equal(floorEligible(["anthropic", "openai"]), false);
const answer = { kind: "avail", model: "codex", status: "ok", head: "h", responding_model: "gpt-6.2-sol" };
assert.equal(accepted(answer, ["google"], ["codex"], { head: "h" }), true);
assert.equal(accepted(answer, ["openai"], ["codex"], { head: "h" }), false);
assert.equal(accepted(answer, ["google"], ["codex"], { head: "other" }), false);
assert.equal(accepted(answer, ["google"], ["std-a"], { head: "h" }), false);
assert.deepEqual(mode({ branch, rows: [gemini] }), { mode: "legacy", reason: "" });
assert.deepEqual(mode({ key: "2026-02-30", branch, rows: [gemini] }), { mode: "uncomputable", reason: "cutover-key-invalid" });
assert.deepEqual(mode({ key: "2026-01-01", branch, rows: [forgedVoid] }), { mode: "family", reason: "" });
assert.deepEqual(mode({ key: "2026-01-01", branch, rows: [] }), { mode: "uncomputable", reason: "cut-date-unknown" });
const ok = (model, responding_model, extra) => ({ kind: "avail", model, status: "ok", responding_model, ...extra });
const un = (model, reason) => ({ kind: "avail", model, status: "unavailable", reason });
const codex = ok("codex", "gpt-6.2-sol");
const claude = ok("claude", "claude-opus-5-5");
const claudeRow = row("claude-opus-5-5", "anthropic", "t3:two");
const review = (rows, avail, extra) => writerReview({ rows, branch, avail, ...extra });
const missing = (rows, ...avail) => review(rows, avail).missing;
assert.deepEqual(missing([gpt], codex), ["openai"], "W1 same family only");
assert.deepEqual(missing([gpt], ok("codex")), ["openai"], "W2 the slug decides without a responding model");
assert.deepEqual(missing([gpt], codex, claude), [], "W3 another family answers");
assert.deepEqual(missing([gpt], ok("coderabbit", "claude-opus-5-5")), ["openai"], "W4 coderabbit names no model");
for (const model of ["codex-adv", "claude-floor", "gemini-floor", "codex-floor"])
  assert.deepEqual(missing([gpt], ok(model)), ["openai"], "W5 " + model + " is no reading unsigned");
assert.deepEqual(review([gpt], [ok("claude-floor")], { floorRead: true }).missing, [], "W5b a signed floor is a Claude reading");
assert.deepEqual(missing([claudeRow, gpt], codex), [], "W6 two writers, one Codex reading is enough");
assert.deepEqual(missing([claudeRow, gpt], claude), ["anthropic"], "W7 two writers, Claude alone is not");
assert.deepEqual(missing([gpt], codex, claude, un("claude", "record-failed")), ["openai"], "W8 a withdrawn reading");
const carried = ok("claude", "claude-opus-5-5", { detail: "trivial-descendant of reviewed head abc1234 (carried by clear-cr-marker)" });
assert.deepEqual(missing([gpt], codex, carried), ["openai"], "W9 a carried row is no reading");
const forgedRow = { ...gpt, lineage_mac: "0".repeat(64) };
assert.deepEqual(review([forgedRow], [codex]).broken, ["signature does not verify: source=t3:one model=gpt-6.2-sol"]);
assert.deepEqual(review([unknown], [codex]).broken, ["writer family unknown: source=t3:one model=auto"]);
assert.equal(review([], [codex]).applies, false, "W10 no writer row, no rule");
const solo = (avail, extra) => review([claudeRow], [claude, ...avail], { requireCross: false, ...extra }).missing;
assert.deepEqual(solo([]), [], "W11 a Claude-only install passes on the Claude review");
assert.deepEqual(solo([un("codex", "critic-skipped"), ok("coderabbit")]), [], "W12 a skip row and CodeRabbit are no answer");
assert.deepEqual(solo([], { requireCross: true }), ["anthropic"], "W13 not with the requirement on");
assert.deepEqual(solo([un("codex", "timeout")]), ["anthropic"], "W14 not when another family answered in any way");
const spent = un("codex", "quota-long");
assert.deepEqual(lanesOut([spent, ok("claude"), ok("coderabbit")]), { out: ["codex(reason=quota-long)"], bad: [] }, "W15 lanes out");
assert.deepEqual(lanesOut([spent, un("gemini-api", "timeout")]).bad, ["gemini-api(status=unavailable,reason=timeout)"], "W16 one other failure");
assert.deepEqual(lanesOut([]), { out: [], bad: [] }, "W17 silence is not out");
assert.deepEqual(lanesOut([], true).out, ["empty-panel"], "W18 an empty panel is");
const floor = (extra, ...avail) => review([claudeRow, gpt], [spent, ok("claude-floor"), ...avail], { floorRead: true, fallback: true, ...extra });
assert.equal(floor({}).standIn, "codex(reason=quota-long)", "W19 the stand-in names the lanes");
assert.deepEqual(floor({}).missing, [], "W19 and reads every writer");
assert.deepEqual(floor({ fallback: false }).missing, ["anthropic"], "W20 not without the setting");
assert.equal(floor({}, un("gemini-api", "timeout")).standIn, "", "W21 not beside another failure");
assert.equal(floor({ floorRead: false }).standIn, "", "W22 not unsigned");
const odd = "feat/a;b'c";
const oddRow = signLineage({ kind: "lineage", branch: odd, kind_of: "model", family: "openai", model: "gpt-6.2-sol", source: "t3:one", actor: "launcher" });
assert.match(writerReview({ rows: [oddRow], branch: odd, avail: [codex] }).way, /--branch 'feat\/a;b'\\''c' --head/, "W23 the printed command quotes the branch");
console.log("M1–M18 family, lineage, mode and acceptance; W1–W23 recorded-writer rule");
JS

module="$LIB/model-family.cjs"
unset CR_IMPL_FAMILY_SINCE
export CR_LEDGER="$WORK/missing-ledger"
repo="$WORK/repo"
git init -q -b main "$repo" || exit 1
test "$(node "$module" family 'opus[1m]')" = anthropic || exit 1
rc=0
test -z "$(node "$module" family o1x)" || exit 1
node "$module" family o1x || rc=$?
test "$rc" -eq 3 || exit 1
test "$(cd "$repo" && node "$module" authors feat/fixture)" = '{"families":[],"unknown":[],"unverified":false,"ready":false}' || exit 1
test "$(node "$module" mode feat/fixture HEAD --default main)" = '{"mode":"legacy","reason":""}' || exit 1
test "$(node "$module" source-state feat/fixture)" = '{}' || exit 1

export CRITICS_JSON="$WORK/critics.json"
printf '%s\n' '{"panel":[{"slug":"codex","provider":"openai-codex"},{"slug":"coderabbit","provider":"github-app"}],"standby":[{"slug":"std-a","origin_nwo":"org/repo"}]}' > "$CRITICS_JSON" || exit 1
. "$LIB/critics-config.sh" || exit 1
test "$(critics_config_slot "$LIB/../cr")" = "$(printf 'codex\thard\nstd-a\tstandby')" || exit 1
test "$(critics_config_resolve | node -pe 'JSON.parse(require("fs").readFileSync(0)).standby[0].origin_nwo')" = org/repo || exit 1
echo "S1row slot ordering and standby metadata"

git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -q --allow-empty -m base || exit 1
git -C "$repo" update-ref refs/remotes/origin/main HEAD || exit 1
writer="$LIB/../handover/set-impl-family.sh"
rc=0
bash "$writer" --model gpt-6.2-sol --source t3:fixture --actor launcher --worktree "$repo" || rc=$?
test "$rc" -eq 11 || exit 1
git -C "$repo" checkout -qb feat/fixture || exit 1
test "$(cd "$repo" && CR_IMPL_FAMILY_SINCE=2000-01-01 node "$module" mode feat/fixture HEAD --default main)" = '{"mode":"family","reason":""}' || exit 1
test "$(cd "$repo" && CR_IMPL_FAMILY_SINCE=2999-01-01 node "$module" mode feat/fixture HEAD --default main)" = '{"mode":"legacy","reason":""}' || exit 1
rc=0
bash "$writer" --model gpt-6.2-sol --source t3:fixture --actor launcher || rc=$?
test "$rc" -eq 12 || exit 1
rc=0
bash "$writer" --model gpt-6.2-sol --source t3:fixture --actor launcher --worktree "$WORK/missing" || rc=$?
test "$rc" -eq 12 || exit 1
mkdir -p "$WORK/no-key" || exit 1
rc=0
HOME="$WORK/no-key" bash "$writer" --model gpt-6.2-sol --source t3:fixture --actor launcher --worktree "$repo" || rc=$?
test "$rc" -eq 14 || exit 1
test ! -e "$repo/.git/cr-critic-scores.jsonl" || exit 1
test ! -e "$CR_LEDGER" || exit 1

stamp() {
  bash "$writer" --model "$1" --source t3:fixture --actor launcher --worktree "$repo"
}
stamp gpt-6.2-sol || exit 1
test ! -e "$CR_LEDGER" || exit 1
export CR_LEDGER="$repo/.git/cr-critic-scores.jsonl"
first_row=$(head -n 1 "$CR_LEDGER") || exit 1
rc=0
stamp auto || rc=$?
test "$rc" -eq 10 || exit 1
stamp gpt-6.2-sol || exit 1
stamp gpt-6.2-sol || exit 1
test "$(wc -l < "$CR_LEDGER" | tr -d ' ')" -eq 3 || exit 1
test "$(head -n 1 "$CR_LEDGER")" = "$first_row" || exit 1
bash "$writer" --void t3:fixture --model gpt-6.2-sol --actor chief --worktree "$repo" || exit 1
test "$(node "$module" source-state feat/fixture | node -pe 'JSON.parse(require("fs").readFileSync(0))["t3:fixture"].family')" = unknown || exit 1
stamp gpt-6.2-sol || exit 1
test "$(node "$module" authors feat/fixture)" = '{"families":["openai"],"unknown":[],"unverified":false,"ready":true}' || exit 1
bash "$writer" --author none --source human:fixture --actor chief --worktree "$repo" || exit 1
test "$(node "$module" source-state feat/fixture | node -pe 'JSON.parse(require("fs").readFileSync(0))["human:fixture"].kind_of')" = none || exit 1
echo "E1, C8 and C13 writer paths"
