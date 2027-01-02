#!/usr/bin/env bash
# evidence: Saving one Setup secret keeps what was typed into the other secret fields, and a save whose audit line could not be written says so on the row and in the server's answer instead of reading plain saved.
# mutate: scripts/config-ui/public/app.js::async function loadSetup() {::+2
# tools: bun
# not-shown: A real browser painting the Setup page (the Playwright journey, https://playwright.dev), and the Telegram group and login writes on the same page, which keep their own messages.
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
[ -f "$src/scripts/config-ui/server.ts" ] && [ -f "$src/scripts/config-ui/public/app.js" ] || fail "the config UI is not in this checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-6888.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT

cat > "$w/check.ts" <<'EOF'
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, dirname, join } from "node:path";

const src = process.argv[2];
const TOKEN = "t".repeat(64);
const bad: string[] = [];
const check = (label: string, ok: boolean) => { console.log(`${ok ? "ok  " : "FAIL"} ${label}`); if (!ok) bad.push(label); };

async function serverSide() {
  const { startServer } = await import(join(src, "scripts/config-ui/server"));
  const dir = mkdtempSync(join(tmpdir(), "ev-6888-srv-"));
  const home = join(dir, "home"), root = join(dir, "root"), project = join(dir, "project"), bin = join(dir, "bin");
  for (const d of [home, root, project, bin]) mkdirSync(d);
  symlinkSync("/bin/bash", join(bin, "bash"));
  const env = { PATH: [dirname(process.execPath), bin].join(delimiter), NODE_ENV: "test", CONFIG_UI_HIMMELCTL: join(src, "scripts/config-ui/tests/stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", HOME: home };
  const state = spawnSync("/bin/bash", [join(src, "scripts/lib/himmel-secrets"), "status", "--root", root], { env: Object.assign({}, process.env, env), encoding: "utf8" }).stdout;
  const off = /^[a-z]+: off$/m.test(state) && env.NODE_ENV === "test";
  check("the server runs with the system store off", off);
  if (!off) { rmSync(dir, { recursive: true, force: true }); return; }
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, root, projectRoot: project, env });
  const post = (body: unknown) => fetch(`http://127.0.0.1:${s.port}/api/setup/secret`, {
    method: "POST", headers: { "content-type": "application/json", origin: `http://127.0.0.1:${s.port}`, "x-himmel-token": TOKEN }, body: JSON.stringify(body) });
  const value = "ev-" + crypto.randomUUID();
  try {
    const ok = await (await post({ name: "JIRA_API_TOKEN", value, op: "set" })).json();
    check("a normal save answers name and status only", JSON.stringify(ok) === JSON.stringify({ name: "JIRA_API_TOKEN", status: "set" }));
    const audit = (readdirSync(home, { recursive: true }) as string[]).find((f) => f.endsWith("actions.jsonl"));
    check("the first save wrote its audit line", !!audit);
    rmSync(join(home, audit ?? "actions.jsonl"), { force: true });
    mkdirSync(join(home, audit ?? "actions.jsonl"), { recursive: true });
    const r = await post({ name: "JIRA_API_TOKEN", value, op: "set" });
    const text = await r.text();
    check("a save whose audit line cannot be appended still answers 200", r.status === 200);
    check("the answer says the audit failed", text.includes('"audit":"failed"'));
    check("the answer does not carry the value", !text.includes(value));
    check("the secret is still stored", (JSON.parse(text) as { status?: string }).status === "set");
  } finally { s.stop(); rmSync(dir, { recursive: true, force: true }); }
}

type Field = { dataset: { secret: string }; value: string; defaultValue: string; selectionStart: number; selectionEnd: number; focus(): void; setSelectionRange(): void };
const field = (name: string): Field => ({ dataset: { secret: name }, value: "", defaultValue: "", selectionStart: 0, selectionEnd: 0, focus() {}, setSelectionRange() {} });

async function pageSide() {
  const page = readFileSync(join(src, "scripts/config-ui/public/app.js"), "utf8");
  const appSrc = page
    .replace(/^import .*$/gm, "").concat("\nglobalThis.__save = saveSecret;\nglobalThis.__msgs = () => setupMsgs;\nglobalThis.__seed = (s) => { setup = s; };\n");
  const names = ["JIRA_EMAIL", "JIRA_API_TOKEN", "JIRA_PROJECT_KEY"];
  let live: Field[] = names.map(field);
  let reply: Record<string, unknown> = {};
  const el = () => ({ textContent: "", innerHTML: "", hidden: false, focus() {}, setSelectionRange() {} });
  const main = { ...el(), set innerHTML(_v: string) { live = names.map(field); }, get innerHTML() { return ""; } };
  const g = globalThis as Record<string, unknown>;
  Object.assign(g, {
    renderInventory: () => "", renderTriage: () => "", renderHeader: () => "", renderProbe: () => "", reviewGateDraft: () => [],
    renderHealth: () => "", verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
    renderToolHealth: () => "", toolHealthLoader: () => ({}), toolHealthHref: () => "",
    boardRefreshDue: () => false, driftSince: () => null, placeRows: () => () => {}, renderBoard: () => "", pinsFromSearch: () => [], searchWithPins: () => "", togglePin: () => ({ pins: [], msg: "" }),
    renderWorkflow: () => "", parseWorkflowRoute: () => null, renderCost: () => "", renderAgentSetup: () => "",
    newUi: () => ({ project: null, section: null, draft: {} }), changesOf: () => [], undoOf: () => ({}), saveSettings: async () => ({}), apiRolesDraft: () => null, render: () => "",
    renderSoaks: () => "", landingPage: (id: string) => id, applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark",
    statusPage: () => ({ render: () => "", mount: () => () => {}, load: async () => {} }), openNotes: () => [], newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null,
    sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, shareKey: () => {}, scrollLinks: () => {},
    fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: () => null, railMarkup: () => "",
    document: {
      querySelector: (q: string) => { const m = /^input\[data-secret="([^"]+)"\]$/.exec(q); return m ? live.find((f) => f.dataset.secret === m[1]) ?? null : q === "#main" ? main : el(); },
      querySelectorAll: (q: string) => (q.startsWith("input[data-secret]") ? live : []),
      getElementById: el, activeElement: null, documentElement: { dataset: {} }, addEventListener() {},
    },
    location: { hash: "#/config?tile=secrets", pathname: "/", search: "", host: "x" }, history: { replaceState() {} },
    fetch: (url: string) => (url === "/api/setup/secret" ? Promise.resolve({ ok: true, status: 200, json: async () => reply }) : new Promise(() => {})),
  });
  const other: unknown = new Proxy(() => other, { get: (_, k) => (k === "then" ? undefined : k === Symbol.toPrimitive ? () => "" : other) });
  for (const [, names] of page.matchAll(/^import \{([^}]*)\}/gm)) for (const n of names.split(",")) g[n.trim().split(" as ").pop()!] ??= other;
  new Function(process.argv[3], appSrc)(() => 0);
  await new Promise((r) => setTimeout(r, 20));
  (g.__seed as (s: unknown) => void)({ secrets: names.map((name) => ({ name, collect: "file", status: "not-set", feature: "core" })) });
  const save = (name: string) => (g.__save as (n: string, op: string, i: Field) => Promise<void>)(name, "set", live.find((f) => f.dataset.secret === name)!);
  const msg = () => (g.__msgs as () => Record<string, string>)().JIRA_EMAIL;

  reply = { name: "JIRA_EMAIL", status: "set" };
  live[0].value = "typed-and-saved"; live[1].value = "typed-not-saved-yet"; live[2].value = "PROJ";
  await save("JIRA_EMAIL");
  check("saving one secret clears only that field", live[0].value === "");
  check("the other typed fields are kept", live[1].value === "typed-not-saved-yet" && live[2].value === "PROJ");
  check("a clean save reads plain saved", msg() === "saved");

  reply = { name: "JIRA_EMAIL", status: "set", audit: "failed" };
  live[0].value = "typed-and-saved";
  await save("JIRA_EMAIL");
  check("a save with a failed audit write still reads saved", /^saved\b/.test(msg() ?? ""));
  check("and names the audit failure on the row", /audit/i.test(msg() ?? "") && /fail/i.test(msg() ?? ""));
}

await serverSide();
await pageSide();
console.log(bad.length ? `${bad.length} check(s) failed` : "all checks held");
process.exit(bad.length ? 1 : 0);
EOF

out="$(cd "$src/scripts/config-ui" && bun run "$w/check.ts" "$src" setInterval 2>&1)"; rc=$? # t13b-ok: names the timer the page calls at load, which the check replaces with a no-op
printf '%s\n' "$out" | grep -E '^(ok  |FAIL|[0-9]+ check|all checks)' || true
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | grep -E 'error|Error' | head -3; fail "a Setup save loses typed fields or hides an audit write failure"; }
echo "EVIDENCE-CLAIM holds"
exit 0
