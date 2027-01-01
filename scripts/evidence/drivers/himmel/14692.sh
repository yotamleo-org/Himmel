#!/usr/bin/env bash
# evidence: no settings list, example file or page offers an Alibaba setting, the rest of an old settings file is still read, the quota gauge passes over an old Alibaba row, and the rules that keep private notes from Alibaba still deny
# verify: fix
# mutate: scripts/telegram/quota-gauge.ts::    if (lane !== "glm" && lane !== "codex" && lane !== "claude") continue;
# mutate-with: if (typeof lane !== "string") continue;
# not-shown: the install wizard on a screen; it asks one question per entry of the settings list read here
# not-shown: an old .env file; scripts/setup/test-migrate-env.sh covers a name there that is not one of Himmel's
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || exit 1
D="$(tmpdir)" || exit 1
trap 'rm -rf "$D"' EXIT
export HOME="$D/home" HIMMEL_CONFIG_DIR="$D/home/.himmel"
mkdir -p "$HIMMEL_CONFIG_DIR" || fail "no scratch home"

offered="$(grep -nE 'ALIBABA_|DASHSCOPE_API_KEY' scripts/himmelctl/lib/config-keys.json scripts/lib/load-dotenv.sh .env.example docs/setup/himmel.conf.example docs/configuration.md docs/internals/config-layers.md)"
case $? in
    0) printf '%s\n' "$offered" | cut -c1-120; fail "a settings list or page still offers Alibaba" ;;
    1) echo "settings lists and pages: no Alibaba" ;;
    *) fail "a settings list or page cannot be read" ;;
esac

printf 'ALIBABA_OPENAI_BASE_URL=https://old.example.invalid\nSKILL_INDEX_DIR=/kept/by/you\n' > "$HIMMEL_CONFIG_DIR/himmel.conf"
cp "$HIMMEL_CONFIG_DIR/himmel.conf" "$D/before.conf" || fail "no copy of the old settings file"
unset SKILL_INDEX_DIR
. scripts/lib/load-dotenv.sh || fail "the settings reader does not load"
load_dotenv SKILL_INDEX_DIR 2> "$D/err" || fail "the old settings file is not read"
echo "old settings file: SKILL_INDEX_DIR=${SKILL_INDEX_DIR:-}"
[ "${SKILL_INDEX_DIR:-}" = /kept/by/you ] || fail "another setting of the old file is lost"
class="$(_himmel_key_class ALIBABA_OPENAI_BASE_URL)"
echo "settings reader: the old Alibaba name is ${class:-not known}"
[ "$class" != config ] || fail "the settings reader still counts the old Alibaba name as a setting"
cmp "$D/before.conf" "$HIMMEL_CONFIG_DIR/himmel.conf" || fail "the old settings file was changed"
[ ! -s "$D/err" ] || { cat "$D/err"; fail "the old settings file now gives a message"; }

grep -nF 'scripts/alibaba/' scripts/cr/impacted-suites.sh
case $? in
    0) fail "the test picker still has a pattern for the deleted folder" ;;
    1) echo "test picker: no pattern for the deleted folder" ;;
    *) fail "the test picker cannot be read" ;;
esac

cat > "$D/read.ts" <<'TS'
const { quotaGaugeRead } = await import(`${process.argv[2]}/scripts/telegram/quota-gauge.ts`);
console.log(Object.keys(quotaGaugeRead({ path: process.argv[3] })).sort().join(" "));
TS
printf '{"v":1,"ts":"2026-07-01T00:00:00Z","lane":"alibaba","source":"x","used_pct":12,"window":null,"reset_at":null,"tier":null,"glm_peak":null,"note":null}\n' > "$D/quota.jsonl"
lanes="$(bun "$D/read.ts" "$PWD" "$D/quota.jsonl")" || fail "the quota gauge does not read the old file"
echo "quota gauge: $lanes"
[ "$lanes" = "claude codex glm" ] || fail "the quota gauge still has an Alibaba row"

denied="$(node -e '
const m = JSON.parse(require("fs").readFileSync("scripts/guardrails/egress-matrix.json", "utf8"));
const rows = (m.rules || []).filter((r) => r.provider === "alibaba");
console.log(rows.length, rows.filter((r) => r.verdict !== "deny").length);')" || fail "the sending rules cannot be read"
echo "sending rules that name Alibaba, and those that do not deny: $denied"
case "$denied" in
    "0 "*) fail "the sending rules no longer name Alibaba" ;;
    *" 0") ;;
    *) fail "a sending rule lets something go to Alibaba" ;;
esac
echo "EVIDENCE-CLAIM holds"
exit 0
