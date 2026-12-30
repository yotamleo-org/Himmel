#!/usr/bin/env bash
# verify: feature
# mutate: scripts/telegram/router.ts::if (verb !== "lockdown") return { kind: "removed", verb: `/${verb}` };
# tools: bun
# evidence: signing a spec adds one row to a list and sends nothing to Telegram, a removed fleet command is named as removed instead of being run, and a tap on an old chief button says it was removed. (the tap answer: https://core.telegram.org/bots/api#answercallbackquery)
# not-shown: a real Telegram chat, the once-a-day send of the list by the running poller, and the reply words inside a real T3 thread (the send not shown is https://core.telegram.org/bots/api#sendmessage)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-daily-list.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

printf '# A plan for the thing\n' > "$w/spec.md"
BRIDGE_ROOT="$w/bridge" HIMMEL_TEST_FIXTURE=1 bash scripts/handover/chief-kit/spec-cc.sh O-1 some-ticket "$w/spec.md" 0 - >"$w/out" 2>&1
rc=$?
echo "listing a signed spec: exit $rc"
[ "$rc" -eq 0 ] || fail "the spec was not listed: $(head -n 1 "$w/out")"
grep -q "A plan for the thing" "$w/bridge/consoles/spec-day.tsv" || fail "the daily list has no row for the spec"
queued="$(find "$w/bridge" -name 'outbox*' | head -n 1)"
[ -z "$queued" ] || fail "signing a spec queued a Telegram message"

cat >"$w/probe.ts" <<'TS'
const { classify } = await import(`${process.cwd()}/scripts/telegram/router.ts`);
const { makeChiefTap } = await import(`${process.cwd()}/scripts/telegram/chief-route.ts`);
const route = classify("/halt now");
console.log(`/halt is read as: ${JSON.stringify(route)}`);
if (route.kind !== "removed") process.exit(1);
const answers: string[] = [];
const tap = makeChiefTap({ root: process.argv[2], authorize: () => true, prompt: async () => 1, picker: async () => true, answer: async (_id: string, text: string) => { answers.push(text); } });
tap({ callback_id: "a", from: 7, chat_id: 7, data: "chief:send" });
await tap.idle();
console.log(`an old button answers: ${answers.join(" | ") || "nothing"}`);
if (!/removed/.test(answers.join(" "))) process.exit(1);
TS

BRIDGE_ROOT="$w/bridge" bun "$w/probe.ts" "$w/bridge" || fail "a fleet command or an old button still works"

echo "EVIDENCE-CLAIM holds"
