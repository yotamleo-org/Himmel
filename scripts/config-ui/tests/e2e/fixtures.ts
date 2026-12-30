// fixture feeds + the server harness. The bundle order and titles
// come from the real scripts/himmelctl/lib/feed-bundles.json, so the suite
// checks the UI renders the CURRENT table order (a reorder there is followed,
// not flagged); the rows are synthetic and deterministic.
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
export const BOARD_PROJECT = "HIMMEL";

const ROOT = resolve(__dirname, "../../../..");
export const BIN = join(ROOT, "scripts/himmelctl/bin.js");
export const BUNDLES: { id: string; title: string }[] = JSON.parse(
  readFileSync(join(ROOT, "scripts/himmelctl/lib/feed-bundles.json"), "utf8"),
).bundles.map((b: { id: string; title: string }) => ({ id: b.id, title: b.title }));

const row = (id: string, health: string, bundle: string, extra: Record<string, unknown> = {}) => ({
  id, source: "item", group: "core", bundle, title: id, health,
  declared: { where: "w", desired: "required", profile: "all" },
  installed: { state: health === "off" ? "absent" : "present", detail: `d-${id}` },
  fires: { state: "unverified", evidence: null, at: null },
  fix: { remedy: "", owner: "user" },
  probedAt: "2026-10-04T14:02:00Z", control: { class: "display-only" }, sensitive: false, ...extra,
});
const toggle = (action: string, target: string) => ({ control: { class: "toggle", action, target } });

export const HIMMEL_ID = { version: "0.9.9", describe: "v0.9.9-3-gabc", commit: "0123456789abcdef0123456789abcdef01234567", checkout: "/srv/himmel-wt" };

export type Variant = { unmapped?: boolean; breakOrder?: boolean; noIdentity?: boolean; clean?: boolean; failDetail?: string; generatedAt?: string };

export function buildFeed(v: Variant = {}) {
  const rows: ReturnType<typeof row>[] = [];
  for (const b of BUNDLES) {
    if (b.id === "bypass") for (let i = 0; i < 48; i++) rows.push(row(`flag:E2E_FLAG_${i}`, "off", "bypass"));
    else if (b.id === "search") { rows.push(row("qmd-binary", "ok", "search")); rows.push(row("doctor:C45-e2e-hit", "ok", "search", { source: "doctor" })); }
    else if (b.id === "guards") {
      if (v.clean) rows.push(row("guard-ok-1", "ok", "guards"), row("guard-ok-2", "ok", "guards"));
      else {
        rows.push(row("guard-fail", "fail", "guards", { fix: { remedy: "fix-guard-cmd", owner: "user" }, installed: { state: "present", detail: v.failDetail ?? "d-guard-fail" } }),
          row("guard-warn", "warn", "guards", { fix: { remedy: "warn-guard-cmd", owner: "user" } }),
          row("guard-ok-1", "ok", "guards"), row("guard-ok-2", "ok", "guards"));
      }
    } else if (b.id === "vault") {
      rows.push(row("pipeline-cadence", "off", "vault", toggle("cadence.arm", "pipeline")), row("vault-ok", "ok", "vault"),
        row("cadence:luna-pipeline", "ok", "vault", { source: "cadence", installed: { state: "present", detail: "armed e2e" }, fires: { state: "yes", evidence: "ran-e2e-evidence", at: "2026-10-04T12:00:00Z" } }));
    }
    else if (b.id === "workflow") rows.push(row("initiative:execute", "ok", "workflow", toggle("config.initiative", "execute")));
    else rows.push(row(`${b.id}-ok`, "ok", b.id));
  }
  if (v.unmapped) rows.push(row("orphan-row", "ok", "not-in-the-table"));
  const bundles = BUNDLES.map((b) => ({ ...b }));
  if (v.breakOrder ?? process.env.E2E_BREAK === "order") [bundles[0], bundles[1]] = [bundles[1], bundles[0]];
  const count = (h: string) => rows.filter((r) => r.health === h).length;
  return {
    schema: "himmel-config-feed/1", generatedAt: v.generatedAt ?? "2026-10-04T14:02:00Z", target: { scope: "user", path: "/x" },
    ...(v.noIdentity ? {} : { himmel: HIMMEL_ID }),
    base: "/b", profileCache: true, bundles, rows,
    summary: { total: rows.length, ok: count("ok"), warn: count("warn"), fail: count("fail"), off: count("off"), info: 0 },
  };
}

export type Alert = { labels: Record<string, string>; annotations: Record<string, string> };
export type TrackerKind = "jira" | "local" | "github" | "none";
export type BootOpts = { ledger?: object[]; handover?: { bullet: string }; prom?: { alerts: Alert[] }; feedDelayMs?: number; tracker?: TrackerKind; board?: boolean;
  /** With seedState alone there is no Jira copy, so Status runs on the database. jiraCopy adds the copy and the other local sources. */
  seedState?: (dir: string) => Record<string, string>; jiraCopy?: boolean; himmelRepo?: string };
const STATUS_FIXTURE = join(__dirname, "../../../state/tests/status-fixture.mjs");
function statusEnv(dir: string, o: BootOpts): Record<string, string | undefined> {
  if (!o.seedState) return {};
  const repo = join(dir, "no-repo");
  mkdirSync(repo, { recursive: true });
  const alone = { HIMMEL_REPO: repo, T3CODE_HOME: join(dir, "no-t3"), HIMMEL_BUCKET_DIR: undefined, GH_REPO: "o/n" };
  return { ...alone, ...o.seedState(dir), ...(o.jiraCopy ? JSON.parse(execFileSync(process.execPath, [STATUS_FIXTURE, dir, "sources"], { encoding: "utf8" })).env : {}) };
}
const boardIssue = (n: number, status: string, cat: string, fv: string, title: string, blockedBy: string[] = [], sector = "") =>
  ["---", `key: "${BOARD_PROJECT}-${n}"`, `type: "Task"`, `status: ${JSON.stringify(status)}`, `statusCategory: ${JSON.stringify(cat)}`, `priority: "Medium"`, `labels: []`,
    `fixVersions: ${fv ? `[${JSON.stringify(fv)}]` : "[]"}`, `parent: null`, ...(sector ? [`sector: ${JSON.stringify(sector)}`] : []), `created: "2026-10-01T00:00:00.000+0000"`,
    `updated: "2026-10-0${Math.min(n, 9)}T10:00:00.000+0000"`, `resolution: null`, "links:", "  blocks: []", `  blocked_by: ${JSON.stringify(blockedBy)}`, "  relates: []",
    "---", "", `# ${BOARD_PROJECT}-${n}: ${title}`, "", "## Description", "", "x", "", "## Comments", "", "_(none)_", ""].join("\n");
function seedBoard(dir: string, mirror: string): Record<string, string> {
  const put = (n: number, ...a: [string, string, string, string, string[]?, string?]) => writeFileSync(join(mirror, `${BOARD_PROJECT}-${n}.md`), boardIssue(n, ...a));
  put(11, "Done", "Done", "v1.1.2", "Old shipped work");
  put(12, "To Do", "To Do", "v1.1.2", "Left open on a released version");
  put(1, "Done", "Done", "v1.1.3", "First chain step", [], "Visibility");
  put(2, "To Do", "To Do", "v1.1.3", "Second chain step", [`${BOARD_PROJECT}-1`], "Visibility");
  put(3, "In Progress", "In Progress", "v1.1.3", "Work in flight", [], "Safety");
  put(4, "In Review", "In Progress", "v1.1.3", "Waiting for review", [], "Safety");
  put(5, "To Do", "To Do", "v1.1.3", "Not in any chain");
  put(21, "To Do", "To Do", "v1.1.4", "Next version work");
  put(6, "To Do", "To Do", "v1.1.3", "Linked across chains", [`${BOARD_PROJECT}-2`]);
  put(7, "To Do", "To Do", "v1.1.3", "Blocked from the next version", [`${BOARD_PROJECT}-21`]);
  put(31, "In Progress", "In Progress", "", "Standing ticket with no version");
  writeFileSync(mirror + ".versions.tsv", "v1.1.2\ttrue\t2026-10-19\nv1.1.3\tfalse\t\nv1.1.4\tfalse\t\n");
  const registry = join(dir, "chain-registry.json"), drift = join(dir, "focus-drift.txt"), known = join(dir, "known-checker-bugs.tsv"), conf = join(dir, "himmel-conf");
  mkdirSync(conf, { recursive: true });
  writeFileSync(registry, JSON.stringify({ schema: "himmel.chain-registry/1", chains: [{ id: "memory", goal: "Memory guard rework chain", members: [`${BOARD_PROJECT}-1`, `${BOARD_PROJECT}-2`] }, { id: "ops", goal: "Ops cleanup chain", members: [`${BOARD_PROJECT}-6`, `${BOARD_PROJECT}-7`] }] }));
  const chainState = join(dir, "chain-state");
  mkdirSync(chainState, { recursive: true });
  writeFileSync(join(chainState, "status-events.jsonl"), JSON.stringify({ ts: "2026-10-30T10:00:00Z", event: "merge", key: `${BOARD_PROJECT}-1`, pr: "7", contract: "yes", result: "moved" }) + "\n");
  writeFileSync(join(chainState, "chain-log.jsonl"), [{ ts: "2026-10-29T10:00:00Z", change: "hold", key: `${BOARD_PROJECT}-6`, kind: "operator", who: "chief", reason: "waiting on the freeze" }, { ts: "2026-10-29T11:00:00Z", change: "release", key: `${BOARD_PROJECT}-6`, who: "chief" }].map((r) => JSON.stringify(r)).join("\n") + "\n");
  writeFileSync(drift, `VERSION-DRIFT ${BOARD_PROJECT}-12 Open on released v1.1.2 | writer=release-manager | fix=jira release request v1.1.3 --verb INTAKE --key ${BOARD_PROJECT}-12\n`
    + `WORKER-COMMENT ${BOARD_PROJECT}-3 the record hash differs from its class hash | writer=sweep | fix=none\nsdrift=2:abc\n`);
  writeFileSync(known, `# checker\tclass\tkey\tedited-at\n${BOARD_PROJECT}-31\tUNOWNED\t${BOARD_PROJECT}-2\t2026-10-30\n`);
  const check = join(dir, "drift-check.sh");
  writeFileSync(check, `sleep 1\necho 'UNOWNED ${BOARD_PROJECT}-2 In Progress, no open PR, no live owner | writer=sweep | fix=none'\necho 'VERSION-DRIFT ${BOARD_PROJECT}-12 Open on released v1.1.2 | writer=release-manager | fix=none'\necho 'sdrift=2:newrun'\n`);
  return { CONFIG_UI_DRIFT_CHECK: check, HIMMEL_FOCUS_DRIFT: drift, HIMMEL_CHAIN_REGISTRY: registry, TICKET_STATUS_STATE_DIR: chainState, DRIFT_SUMMARY_KNOWN: known, HIMMEL_CONFIG_DIR: conf };
}
export const GH_ISSUES = [
  { number: 21, title: "Open gh issue", state: "OPEN", stateReason: "", labels: [], milestone: { number: 1, title: "m1" }, updatedAt: "2026-10-01T00:00:00Z" },
  { number: 22, title: "Closed gh issue", state: "CLOSED", stateReason: "COMPLETED", labels: [], milestone: { number: 1, title: "m1" }, updatedAt: "2026-10-02T00:00:00Z" },
];
export type Harness = {
  url: string; home: string; argv: () => string[]; argvFile: string; stateFiles: () => string[]; stop: () => Promise<void>;
  ledgerLines: () => number; writeLedger: (rows: object[]) => void; setBullet: (bullet: string) => void; legDoc: string;
  writeFeed: (v: Variant) => void;
};

const writeRows = (file: string, rows: object[]) => { mkdirSync(join(file, ".."), { recursive: true }); writeFileSync(file, rows.map((r) => JSON.stringify(r) + "\n").join("")); };

export const spawnServer = (args: string[], env: NodeJS.ProcessEnv): ChildProcess =>
  spawn("node", args, { env, stdio: ["ignore", "pipe", "pipe"], detached: true });

export async function stopChild(child: ChildProcess, dir: string, graceMs = 5_000): Promise<void> {
  const signal = (sig: NodeJS.Signals) => { try { process.kill(-child.pid!, sig); } catch { child.kill(sig); } };
  const exit = new Promise<void>((r) => {
    if (child.exitCode !== null || child.signalCode !== null || child.pid === undefined) return r();
    child.once("exit", () => r());
  });
  signal("SIGTERM");
  const escalate = setTimeout(() => signal("SIGKILL"), graceMs);
  await exit;
  clearTimeout(escalate);
  signal("SIGKILL");
  rmSync(dir, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
}

export async function boot(v: Variant = {}, o: BootOpts = {}): Promise<Harness> {
  const dir = mkdtempSync(join(tmpdir(), "cfgui-e2e-"));
  const feed = join(dir, "feed.json"), argv = join(dir, "argv"), state = join(dir, "state"), cad = join(dir, "cad"), home = join(dir, "home");
  for (const d of [state, home]) mkdirSync(d, { recursive: true });
  writeFileSync(feed, JSON.stringify(buildFeed(v)));
  writeFileSync(argv, "");
  const ledger = join(home, ".himmel", "cadence-ledger.jsonl");
  if (o.ledger) writeRows(ledger, o.ledger);
  const projectKey = o.board ? BOARD_PROJECT : "ACME";
  const hroot = join(dir, "handover"), legDoc = join(hroot, "himmel", `${projectKey}-9999-N1-e2e-worker-RESUME.md`);
  mkdirSync(join(hroot, "himmel"), { recursive: true });
  const setBullet = (b: string) => writeFileSync(legDoc, `# worker\n\n## Results\n- 02:00 LIVE — started\n${b}\n`);
  if (o.handover) {
    setBullet(o.handover.bullet);
    writeFileSync(join(hroot, "himmel", "c.fleet.json"), JSON.stringify({ schema: 1, workers: [{ doc: legDoc, label: "N1", added: "2026-10-05T00:00:00Z" }] }));
  }
  const tracker = o.tracker ?? "jira", mirror = join(dir, "mirror"), ghBin = join(dir, "bin"), gh = join(ghBin, "gh");
  mkdirSync(mirror, { recursive: true });
  mkdirSync(ghBin, { recursive: true });
  if (tracker === "jira" && !o.seedState) writeFileSync(join(mirror, `${projectKey}-1.md`), `---\nkey: "${projectKey}-1"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: []\nfixVersions: ["v1.1.3"]\nupdated: "2026-10-01T00:00:00.000+0000"\nresolution: null\n---\n\n# ${projectKey}-1: e2e ticket\n`);
  const boardEnv = o.board ? seedBoard(dir, mirror) : {};
  writeRows(join(home, ".himmel", "eval-runs.jsonl"), []);
  if (!o.board) writeRows(join(home, ".himmel", "state", "status-events.jsonl"), []);
  const store = join(dir, "tracker-store");
  if (tracker === "local") mkdirSync(store, { recursive: true });
  const ghStub = [
    "#!/bin/sh",
    'if [ "$1" = "--version" ]; then echo "gh version 2.0.0-stub"; exit 0; fi',
    ...(tracker === "github" ? [
      'case "$1 $2" in',
      '  "auth status") exit 0 ;;',
      `  "issue list") cat <<'EOF'\n${JSON.stringify(GH_ISSUES)}\nEOF`,
      "    exit 0 ;;",
      "esac",
    ] : []),
    "exit 1",
  ].join("\n") + "\n";
  writeFileSync(gh, ghStub);
  chmodSync(gh, 0o755);
  let prom: Server | undefined;
  let promUrl = "http://127.0.0.1:1";
  if (o.prom) {
    prom = createServer((req, res) => {
      res.setHeader("content-type", "application/json");
      res.end(req.url === "/api/v1/alerts" ? JSON.stringify({ status: "success", data: { alerts: o.prom!.alerts.map((a) => ({ ...a, state: "firing" })) } }) : "{}");
    });
    await new Promise<void>((ok) => prom!.listen(0, "127.0.0.1", ok));
    promUrl = `http://127.0.0.1:${(prom.address() as { port: number }).port}`;
  }
  const stubCad = join(ROOT, "scripts/config-ui/tests/stub-cadence.sh");
  for (const c of ["scripts/luna/pipeline-cadence.sh", "scripts/luna/graphmap-cadence.sh", "scripts/luna/qmd-cadence.sh", "scripts/doctor-cadence.sh"]) {
    mkdirSync(join(cad, c, ".."), { recursive: true });
    copyFileSync(stubCad, join(cad, c));
  }
  const env: Record<string, string | undefined> = {
    ...process.env, PATH: `${ghBin}:${process.env.PATH ?? ""}`, HOME: home, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_LUNA_CONFIG_PATH: join(home, ".himmel", "config.json"), CONFIG_UI_HIMMELCTL: join(__dirname, "e2e-stub.js"), CONFIG_UI_IDLE_MS: "300000",
    HIMMEL_CONFIG_AUDIT_ENV_FILE: join(home, "fixture.env"),
    HIMMEL_REPORT_CADENCE_ROOT: cad, E2E_FEED: feed, STUB_ARGV: argv, STUB_STATE: state,
    HIMMEL_FOCUS_DRIFT: undefined, TRACKER_HANDOVERS_DIR: undefined, HIMMEL_CHAIN_REGISTRY: undefined, TICKET_STATUS_STATE_DIR: undefined,
    ...boardEnv, TRACKER: tracker, HIMMEL_JIRA_MIRROR: mirror, JIRA_PROJECT_KEY: projectKey, ...(tracker === "github" ? { GH_CMD: gh } : {}), ...(tracker === "local" ? { TRACKER_STORE: store } : {}),
    ...statusEnv(dir, o), ...(o.himmelRepo ? { HIMMEL_REPO: o.himmelRepo } : {}),
    HANDOVER_DIR: hroot, HIMMEL_PROMETHEUS_URL: promUrl, HIMMEL_FLOW_EXPORTER_PORT: "1", E2E_FEED_DELAY_MS: String(o.feedDelayMs ?? 0),
  };
  if (!env.KSTUB_STORE) env.HIMMEL_SECRETS_KEYRING = "off";
  delete env.CADENCE_USAGE_LEDGER;
  delete env.TELEGRAM_ENV; delete env.TELEGRAM_BOT_TOKEN;
  for (const k of Object.keys(env)) if (k === "CLAUDECODE" || k.startsWith("CLAUDE_CODE_")) delete env[k];
  const child = spawnServer([BIN, "ui", "--port", "0"], env as NodeJS.ProcessEnv);
  let timer: ReturnType<typeof setTimeout> | undefined;
  const url = await new Promise<string>((ok, fail) => {
    let buf = "", err = "";
    child.stderr!.on("data", (d) => (err += d));
    child.stdout!.on("data", (d) => {
      buf += d;
      const m = /(http:\/\/127\.0\.0\.1:\d+)\/(?:agui\/)?(#t=[0-9a-f]{64})/.exec(buf);
      if (m) ok(`${m[1]}/${m[2]}`);
    });
    child.on("error", fail);
    child.on("exit", (c) => fail(new Error(`himmelctl ui exited ${c}: ${err}`)));
    timer = setTimeout(() => fail(new Error("himmelctl ui printed no URL in 15 s")), 15_000);
  }).catch(async (e) => {
    prom?.close();
    await stopChild(child, dir);
    throw e;
  }).finally(() => clearTimeout(timer));
  return {
    url, home,
    argv: () => readFileSync(argv, "utf8").split("\n").filter(Boolean),
    argvFile: argv,
    stateFiles: () => (existsSync(state) ? readdirSync(state) : []),
    ledgerLines: () => (existsSync(ledger) ? readFileSync(ledger, "utf8").split("\n").filter(Boolean).length : 0),
    writeLedger: (rows) => writeRows(ledger, rows),
    writeFeed: (nv) => writeFileSync(feed, JSON.stringify(buildFeed(nv))),
    setBullet,
    legDoc,
    stop: async () => {
      prom?.close();
      await stopChild(child, dir);
    },
  };
}
