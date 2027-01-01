#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/status-reader.ts::return { next_action: shown, mark:
# tools: bun
# evidence: the Status page's reader, run under Bun (https://bun.com) over a made-up ledger, gives the next step of a need with its file path shown as (file) and an address as it is
# not-shown: the rendered line in a real browser (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-reader.ts ] || fail "no status reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13638.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir "$w/bucket" "$w/home" "$w/mirror" "$w/handover" "$w/config" "$w/state" || fail "no scratch directory"
row='"kind":"step","actor":"operator","action":"next-step","capability":"own-account","due":"2027-02-01","key":"PROJ-4"'
printf '{"op":"add","id":"o1",%s,"text":"Check one","next_action":"Run ~/x/sign.sh now"}\n' "$row" >"$w/bucket/owed.jsonl"
printf '{"op":"add","id":"o2",%s,"text":"Check two","next_action":"Open /api/status and read it"}\n' "$row" >>"$w/bucket/owed.jsonl"

cat >"$w/check.mjs" <<'EOF'
const [repo, w] = process.argv.slice(2);
const { createStatusReader } = await import(`${repo}/scripts/config-ui/status-reader.ts`);
const env = { PATH: process.env.PATH, GH_CMD: "false", HIMMEL_STATUS_OPERATOR_VIEW: "on", HOME: `${w}/home`, HANDOVER_DIR: `${w}/handover`, HIMMEL_BUCKET_DIR: `${w}/bucket`, HIMMEL_JIRA_MIRROR: `${w}/mirror`, JIRA_PROJECT_KEY: "PROJ", HIMMEL_CONFIG_DIR: `${w}/config`, TICK_STATE_DIR: `${w}/state`, TICKET_STATUS_STATE_DIR: `${w}/state` };
const reader = createStatusReader({ env, senv: () => env, repo: w, now: () => Date.now(), redact: (s) => s });
const { asks } = await reader.needs();
for (const a of [...asks].sort((x, y) => x.id.localeCompare(y.id))) console.log(a.todo);
process.exit(0);
EOF
seen="$(HOME="$w/home" bun "$w/check.mjs" "$repo" "$w")" || fail "the reader did not load"
echo "$seen"
[ "$seen" = "Run (file) now
Open /api/status and read it" ] || fail "the next step shows a path, or hides an address"
echo "EVIDENCE-CLAIM holds"
