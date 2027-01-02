#!/usr/bin/env bash
# evidence: Breakdown on the Status page of the config UI (served by Bun, https://bun.sh/docs/api/http) shows the open pull requests that hang, read from himmel-state.db: how many, which one the longest and on whom, grouped by who has to act; a pull row for an older commit does not apply to the new head, a pull request without a current-head step is counted apart, and a ticket lists its recorded events, the newest first
# verify: feature
# mutate: scripts/config-ui/status-way.ts::groups.set(who, [
# not-shown: the look in a real browser, the live state database, and merge steps that nothing writes yet, such as review rounds; the events are made up with the real schema (https://www.sqlite.org/json1.html)
# tools: bun
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/state/tests/status-fixture.mjs ] || fail "no state database fixture at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
w="$(mktemp -d "${TMPDIR:?}/ev-8621.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

cat > "$w/check.ts" <<'TS'
import { mkdirSync } from "node:fs";
import { join } from "node:path";
const [, , dir, repo] = process.argv, load = (file: string) => import(join(repo, "scripts", file));
const { HEAD, seedStatusDb } = await load("state/tests/status-fixture.mjs"), { openWriter, transact } = await load("state/db.mjs");
const at = (hours: number) => new Date(Date.now() - hours * 3_600_000).toISOString(), [B, C, D] = ["b", "c", "d"].map((x) => x.repeat(40));
const seen = (number: number, branch: string, head: string, ts: string) => ["pr.seen", `o/n#${number}`, { repo: "o/n", number, branch, author: "human", is_draft: 0, is_fork: 0, created_at: ts, head }, ts];
const step = (key: string, number: number, head_sha: string, name: string, ts: string) => ["pr.go_step", key, { number, head_sha, step: name }, ts];
const pull = (id: string, number: number, ticket: string, head: string, name: string, waits_for: string, ts: string) =>
  ["row.open", id, { id, type: "pull", data: { repo: "o/n", number, ticket, head, step: name, since: ts, waits_for, hold_reason: "", checks: "passed", conflict: "no", queued: name === "Queued to merge" ? "yes" : "no", merged_at: "" } }, ts];
const seeded = seedStatusDb(dir), db = openWriter(seeded.dbPath);
const events = [seen(21, "proj-1-month", B, at(90)), pull("pull-21", 21, "PROJ-1", B, "Queued to merge", "merge program", at(72)), seen(22, "proj-7-print", C, at(60)), step("PROJ-7", 22, C, "go-signed", at(50)), pull("pull-22", 22, "PROJ-7", C, "Queued to merge", "merge program", at(50)), seen(22, "proj-7-print", D, at(26)), pull("pull-12", 12, "PROJ-2", HEAD, "On hold", "chief", at(5))];
transact(db, (tx: any) => { for (const [kind, subject, body, ts] of events) tx.append({ kind, subject, body, ts, actor: "seed", actor_role: "ingest", trust: "claim", source: "driver" }); }, { fence: { generation: 1, run: "seed-run" } });

class El {
  children: any[] = []; dataset: any = {}; attrs: any = {}; className = ""; style = { setProperty() {} };
  constructor(readonly tag: string) {}
  append(...kids: any[]) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids: any[]) { this.children = kids; }
  querySelector(tag: string) { return this.find((e) => e.tag === tag)[0]; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want: (e: El) => boolean): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  cls(name: string) { return this.find((e) => e.className === name); }
}
const { startServer } = await load("config-ui/server.ts"), { breakdown } = await load("config-ui/public/status-breakdown.js"), { ticketPage } = await load("config-ui/public/status-ticket.js");
(globalThis as any).document = { createElement: (tag: string) => new El(tag) };
const root = join(dir, "root"), token = "e".repeat(64), { PATH } = process["env"];
mkdirSync(root);
const none = join(dir, "none"), s = startServer({ onIdle: () => {}, port: 0, token, env: { PATH, NODE_ENV: "test", HANDOVER_DIR: root, CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", HIMMEL_CONFIG_DIR: join(dir, "conf"), HIMMEL_JIRA_MIRROR: none, HIMMEL_REPO: none, T3CODE_HOME: none, GH_REPO: "o/n", ...seeded.env } });
try {
  const get = async (query: string) => (await fetch(`http://127.0.0.1:${s.port}/api/status${query}`, { headers: { "X-Himmel-Token": token } })).json() as Promise<any>;
  const model = { ...(await get("")), closed: (await get("?part=closed")).tickets, more: { "PROJ-7": await get("?part=ticket&t=PROJ-7") } };
  const [view] = breakdown(model, {}, () => {}).cls("w21-way"), [record] = ticketPage(model, { t: "PROJ-7" }, () => {}).cls("w21-record");
  console.log("says:", view?.find((e: El) => e.tag === "h2")[0].textContent ?? "nothing");
  for (const g of view?.cls("w21-waygrp") ?? []) console.log("group:", g.attrs["aria-label"], "|", g.cls("w21-wayrow").map((r: El) => r.dataset.way).join(" "));
  console.log("older commit:", view?.find((e: El) => e.dataset.way === "o/n#22")[0]?.cls("w21-said")[0].textContent ?? "nothing");
  console.log("record:", record?.cls("w21-ev").map((r: El) => (r.children[1] as El).textContent).join(" | ") ?? "nothing");
} finally {
  s.stop();
  db.close(); // not before: on macOS, Bun cannot read a WAL database that no writer holds open
}
process.exit(0);
TS

out="$(bun "$w/check.ts" "$w" "$PWD" 2>&1)" || { printf '%s\n' "$out"; fail "the page could not be read"; }
printf '%s\n' "$out"
want='says: 2 pull requests hang. PR #21 has waited longest: 3 days, for the merge program. 3 more have no step recorded yet, so this page cannot say whether they hang.
group: The merge program has to act: 1 | o/n#21
group: The chief has to act: 1 | o/n#12
group: No step recorded yet: 3 | o/n#13 o/n#14 o/n#22
older commit: No step recorded yet
record: No agent has it | PR #22 got new commits | PR #22: Go signed | PR #22 was first seen open'
[ "$out" = "$want" ] || fail "the page does not show what hangs, since when and on whom"
echo "EVIDENCE-CLAIM holds"
