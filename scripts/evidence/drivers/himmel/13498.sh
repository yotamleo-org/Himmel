#!/usr/bin/env bash
# evidence: Nine steps of the Workflow page count their ticket from a record that is already there: on hold, a file held by another agent, your signature, a proof run, close or keep, a blocked start, the review limit, a pull request held back and a signed go. A record that cannot be read gives a dash and no zero, and each ticket stands in one step (its rows: https://bun.sh/docs/cli/test).
# not-shown: the page over the live records of a station, and the reads of the state database and the design folder, which the config-ui status tests hold (https://bun.sh)
# verify: fix
# tools: bun
# mutate: scripts/config-ui/status-waits.ts::const LIMIT = 3
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"
[ -f scripts/config-ui/status-model.ts ] || fail "no Status model at this ref"

w="$(mktemp -d "${TMPDIR:?}/13498.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

rounds="$w/git/cr-review-rounds/feat" starts="$w/acks" runs="$w/state/proof-launch"
mkdir -p "$rounds" "$starts" "$runs" || fail "no scratch folders"
echo 3 > "$rounds/proj-7-x.round"
printf 'class=SHIP-STEP\nts=1000\n' > "$starts/feat+proj-6-x.page"
printf '{"key":"PROJ-4","outcome":"launched"}\n' > "$runs/PROJ-4-a-1.json"

cat > "$w/steps.ts" <<'EOF'
const [repo, w] = process.argv.slice(2), ui = `${repo}/scripts/config-ui`;
const { buildStatus } = await import(`${ui}/status-model.ts`);
const { workflow } = await import(`${ui}/public/status-workflow.js`);
const { default: chain } = await import(`${ui}/public/chain-w21.json`);
const { readWaits } = await import(`${ui}/status-waits.ts`).catch(() => ({ readWaits: () => undefined }));
class El {
  children: any[] = []; dataset: any = {}; style = { setProperty() {} }; className = "";
  constructor(public tag: string) {}
  append(...kids: any[]) { this.children.push(...kids); }
  setAttribute() {}
  set textContent(v: any) { this.children = [String(v)]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
}
(globalThis as any).document = { createElement: (t: string) => new El(t) };
const STEPS = [["x6", "On hold"], ["x7", "File held"], ["x5", "Your signature"], ["x23", "Proof run"], ["x24", "Close or keep"], ["x8", "Start blocked"], ["s33", "Review limit"], ["x13", "Held back"], ["s27", "Go signed"]];
const issue = (k: number, prog = false) => ({ k, p: "PROJ", sn: prog ? "In Progress" : "To Do", cat: prog ? "In Progress" : "To Do", res: "", fv: ["v1"], labels: [], sector: "", upd: "", title: `Ticket ${k}`, blockedBy: [], type: "Story", priority: "", parent: null, created: "" });
const src = (state: string) => Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: id === "jira" ? "ok" : state, stale: false }]));
const pr = (number: number) => ({ repo: "o/n", number, ticket: `PROJ-${number}`, branch: `feat/proj-${number}-x`, author: "human", head: "h1", draft: false });
const hold = (n: number, kind: string) => ({ ticket: `PROJ-${n}`, kind, reviewBy: null });
const env = { HOME: w, HIMMEL_DENIAL_ACK_DIR: `${w}/acks`, TICKET_STATUS_STATE_DIR: `${w}/state` };
const jira = { issues: new Map([1, 2, 3, 4, 5, 6, 7, 8, 9].map((k) => [`PROJ-${k}`, issue(k, k === 6 || k === 7)])), versions: [{ n: "v1", rel: false, date: "" }], current: "v1" };
const none = { git: null, t3: [], workers: {}, promises: null, github: null, slug: "o/n", jira };
const empty = { enabled: true, lastIngest: null, tickets: [], queue: [], openSubtasks: new Map(), partial: new Set(), rows: [], gone: [] };
const there = { ...none, sources: src("ok"), specsRead: true, waits: readWaits(env, `${w}/git`),
  db: { ...empty, holds: [hold(1, "gate"), hold(2, "file-collision")], prs: [pr(8), pr(9)], parked: [{ repo: "o/n", name: "8" }], signed: [{ pr: 9, head: "h1" }] },
  questions: [{ actor: "operator", source: "unsigned spec", key: "PROJ-3", title: "", ctx: "", act: "" }], owed: [{ id: "v1", kind: "proof", key: "PROJ-5", actor: "chief", action: "validate-proof", text: "" }] };
const unread = { ...none, sources: src("error"), db: null, questions: null, owed: null };
for (const [name, facts] of [["there", there], ["not read", unread]] as const) {
  const { model } = buildStatus(facts as any, null, 0), page = workflow({ ...model, closed: [], chain, chainNotes: null }, { wv: "lanes" }, () => {}) as any as El;
  const said = STEPS.map(([id, label]) => `${label}: ${page.all().find((e) => e.dataset.k === id)?.all()[0].textContent}`);
  console.log(`${name} | ${said.join(" | ")} | in all: ${model.stages.flatMap((s: any) => s.steps).reduce((n: number, s: any) => n + (s.count ?? 0), 0)}`);
}
EOF
seen="$(bun "$w/steps.ts" "$PWD" "$w")" || fail "the Workflow page did not run"
echo "$seen"
[ "$seen" = "there | On hold: 1 ticket | File held: 1 ticket | Your signature: 1 ticket | Proof run: 1 ticket | Close or keep: 1 ticket | Start blocked: 1 ticket | Review limit: 1 ticket | Held back: 1 ticket | Go signed: 1 ticket | in all: 9
not read | On hold: – | File held: – | Your signature: – | Proof run: – | Close or keep: – | Start blocked: – | Review limit: – | Held back: – | Go signed: – | in all: 9" ] || fail "a step with a record shows no ticket, or a record that was not read shows a number"
echo "EVIDENCE-CLAIM holds"
