#!/usr/bin/env bash
# evidence: jira move copies every comment of a source with more than one page of them, and a move that cannot read them all is refused before anything is written (https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issue-comments/)
# verify: fix
# mutate: scripts/jira/src/commands/move.ts::throw new Error(`read ${totalComments} of
# tools: bun
# not-shown: a real Jira and its real page size, the stand-in serves 100 per page; the built dist and the commander argument parsing (https://vitest.dev/guide/)
set -uo pipefail

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/commands/move.ts ] || { echo "setup: no move.ts"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13902.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/conf" || { echo "setup: fixture folders"; exit 2; }
printf 'JIRA_TEST_PROJECT=DST\n' > "$w/conf/himmel.conf"

cat > "$w/run.ts" <<'TS'
const { registerMove } = await import(process.cwd() + "/scripts/jira/src/commands/move.ts");
const total = 150, readable = Number(process.env.STUB_READABLE);
let copied = 0, writes = 0, closed = false;
const json = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json" } });
const doc = (t: string) => ({ type: "doc", version: 1, content: [{ type: "paragraph", content: [{ type: "text", text: t }] }] });
globalThis.fetch = (async (u: any, init: any = {}) => {
  const url = new URL(String(u)), m = init.method ?? "GET", p = url.pathname.replace("/rest/api/3", "");
  if (m !== "GET") writes++;
  if (m === "GET" && p === "/issue/SRC-1/comment") {
    const at = Number(url.searchParams.get("startAt") ?? 0);
    return json({ startAt: at, maxResults: 100, total, comments: Array.from({ length: Math.max(0, Math.min(100, readable - at)) }, (_, i) => ({ id: String(at + i + 1), author: { displayName: "Made Up" }, created: "2026-01-01", body: doc("comment " + (at + i + 1)) })) });
  }
  if (m === "POST" && p === "/issue/DST-1/comment") copied++;
  if (m === "POST" && p === "/issue/SRC-1/transitions") closed = true;
  if (m === "GET" && p === "/issue/SRC-1/transitions") return json({ transitions: [{ id: "31", name: "Done", to: { name: "Done", statusCategory: { key: "done" } } }] });
  if (m === "GET" && p.startsWith("/issue/SRC-1")) return json({ key: "SRC-1", fields: { summary: "made-up ticket", issuetype: { name: "Task" }, description: doc("made up"), status: closed ? { name: "Done", statusCategory: { key: "done" } } : { name: "To Do", statusCategory: { key: "new" } }, labels: [], issuelinks: [] } });
  if (m === "GET" && p === "/project/DST") return json({ key: "DST", id: "2" });
  if (m === "POST" && p === "/issue") return json({ key: "DST-1" }, 201);
  if (m === "POST") return json({ id: "9" }, 201);
  return json({ issues: [], values: [], comments: [], transitions: [], fields: {} });
}) as typeof fetch;
process.on("exit", (code) => console.log(`RESULT exit=${code} copied=${copied} writes=${writes}`));
let action: any;
const program: any = new Proxy({}, { get: (_, name) => (...a: unknown[]) => { if (name === "action") action = a[0]; return program; } });
registerMove(program);
await action("SRC-1", { toProject: "DST", type: "Epic", labels: "standalone", targetStatus: "Done", dryRun: false });
TS

run() {
    env HOME="$w/home" HIMMEL_CONFIG_DIR="$w/conf" HIMMEL_SECRETS_KEYRING=off STUB_READABLE="$1" \
        JIRA_BASE_URL=http://127.0.0.1:9 JIRA_ALLOW_HOST=127.0.0.1:9 JIRA_EMAIL=a@example.invalid \
        JIRA_API_TOKEN=made-up JIRA_PROJECT_KEY=SRC bun "$w/run.ts" 2>&1
}

echo "1. a source with 150 comments, all readable"
all="$(run 150)"
printf '%s\n' "$all" | grep -E '^(Copied|RESULT|jira move)'
echo "2. a source that reports 150 comments and hands over 100"
short="$(run 100)"
printf '%s\n' "$short" | grep -E '^(Copied|RESULT|jira move)'

case "$all" in *"RESULT exit=0 copied=150 "*) ;; *) printf '%s\n' "$all" | tail -6; echo "EVIDENCE-CLAIM fails: not every comment was copied"; exit 1 ;; esac
case "$short" in *"RESULT exit=2 copied=0 writes=0"*) ;; *) echo "EVIDENCE-CLAIM fails: a move with unread comments was not refused before writing"; exit 1 ;; esac
echo "EVIDENCE-CLAIM holds"
