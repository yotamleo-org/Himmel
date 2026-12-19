// test-nav-layers (plan Q11, spec 5.10): the rail groups Project, Chief, Maintainer and System, and shows a Chief or
// Maintainer entry only when GET /api/layers says its page's source read is present, a group only when one entry is.
import { afterEach, describe, expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as nav from "../public/nav.js";
import { startServer } from "../server";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "a".repeat(64);
const NOW = Date.parse("2026-11-01T09:30:00Z");
const DAY = "2026-10-31";
const KP = "ACME";
const TICKET = `${KP}-1`;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const n = nav as any;
const groupsOf = (html: string) => [...html.matchAll(/data-group="([^"]+)"/g)].map((m) => m[1]);
const idsOf = (html: string) => [...html.matchAll(/data-page="([^"]+)"/g)].map((m) => m[1]);
const ABSENT = { shift: false, report: false, fleet: false, toolhealth: false, workflow: false, cost: false };
const PRESENT = { shift: true, report: true, fleet: true, toolhealth: true, workflow: true, cost: true };

function machine(maintainer: boolean) {
  const dir = mkdtempSync(join(tmpdir(), "nav-layers-"));
  const home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(home); mkdirSync(root);
  execFileSync("git", ["init", "-q", root]);
  const env: Record<string, string | undefined> = { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" };
  if (maintainer) {
    const handover = join(dir, "handover"), store = join(dir, "usage"), state = join(dir, "state");
    mkdirSync(handover); mkdirSync(store); mkdirSync(state);
    writeFileSync(join(store, "records.jsonl"), "");
    writeFileSync(join(state, "status-events.jsonl"), [
      { ts: `${DAY}T10:00:00Z`, event: "live", key: TICKET, pr: "" },
      { ts: `${DAY}T10:20:00Z`, event: "pr-open", key: TICKET, pr: "11" },
    ].map((e) => JSON.stringify(e)).join("\n") + "\n");
    const ledger = join(dir, "eval-runs.jsonl");
    writeFileSync(ledger, JSON.stringify({ kind: "eval-run", eval: "leg-trajectory", run_id: "leg-1", status: "ok", ts: `${DAY}T12:00:00Z`, lane: "native", model: "m", config: {},
      meta: { leg: true, started_ts: Date.parse(`${DAY}T12:00:00Z`), tool_health: [{ agent: { id: "main" }, tool: "Bash", calls: 3, failures: 0, errors: 0, denials: 0, day: DAY }] } }) + "\n");
    Object.assign(env, { HANDOVER_DIR: handover, HIMMEL_USAGE_STORE: store, TICKET_STATUS_STATE_DIR: state, HIMMEL_EVAL_RUNS_LEDGER: ledger });
  }
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, now: () => NOW, env });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return async () => {
    const r = await fetch(`http://127.0.0.1:${s.port}/api/layers`, { headers: { "x-himmel-token": TOKEN } });
    expect(r.status).toBe(200);
    return r.json();
  };
}

describe("test-nav-layers", () => {
  test("an adopter machine (every maintainer source absent): no Chief or Maintainer entry, no Soaks", async () => {
    const layers = await machine(false)();
    expect(layers).toEqual(ABSENT);
    const html = n.railMarkup({ token: TOKEN, current: "config", layers });
    expect(groupsOf(html)).toEqual(["project", "system"]);
    expect(idsOf(html)).toEqual(["config", "board", "health", "agentsetup", "docs"]);
    expect(idsOf(html)).not.toContain("soaks");
  });

  test("a maintainer machine (the sources present): all four groups, still no Soaks", async () => {
    const layers = await machine(true)();
    expect(layers).toEqual(PRESENT);
    const html = n.railMarkup({ token: TOKEN, current: "config", layers });
    expect(groupsOf(html)).toEqual(["project", "chief", "maintainer", "system"]);
    expect(idsOf(html)).toEqual(["config", "board", "shift", "report", "fleet", "toolhealth", "workflow", "cost", "health", "agentsetup", "docs"]);
    expect(idsOf(html)).not.toContain("soaks");
  });

  test("an entry shows only when present, a group only when one of its entries is", () => {
    const only = (o: Record<string, boolean>) => n.navLinks({ here: "console", token: TOKEN, current: "config", layers: { ...ABSENT, ...o } }).map((l: { id: string }) => l.id);
    expect(only({ cost: true })).toEqual(["config", "board", "cost", "health", "agentsetup", "docs"]);
    expect(groupsOf(n.railMarkup({ token: TOKEN, current: "config", layers: { ...ABSENT, fleet: true } }))).toEqual(["project", "chief", "system"]);
    expect(groupsOf(n.railMarkup({ token: TOKEN, current: "config" }))).toEqual(["project", "system"]);
  });

  test("one Board, and no console, config chief or preview label anywhere on the rail", () => {
    for (const here of ["console", "agui"]) {
      const labels = n.navLinks({ here, token: TOKEN, current: "fleet", run: "r1", layers: PRESENT }).map((l: { label: string }) => l.label);
      expect(labels.filter((l: string) => /board/i.test(l))).toEqual(["Board"]);
      for (const l of [...labels, ...n.GROUPS.map((g: { label: string }) => g.label)]) expect(l).not.toMatch(/console|config chief|preview/i);
    }
    expect(n.GROUPS.map((g: { label: string }) => g.label)).toEqual(["Project", "Chief", "Maintainer", "System"]);
    expect(readFileSync(join(import.meta.dir, "../public/index.html"), "utf8")).not.toMatch(/config chief/i);
  });

  test("the landing follows the layers: a hidden page lands on Configure", () => {
    expect(n.landingPage("shift", ABSENT)).toBe("config");
    expect(n.landingPage("cost", ABSENT)).toBe("config");
    expect(n.landingPage("health", ABSENT)).toBe("health");
    expect(n.landingPage("shift", PRESENT)).toBe("shift");
  });
});
