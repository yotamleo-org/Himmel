#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/public/render.js::if (drawn) catOpen[id] = drawn.open;
# tools: bun
# evidence: on the Configure page, drawn by its own renderer (Bun, https://bun.com/docs/runtime/typescript), a folded block that was just opened or closed by a click stays that way when the page is drawn again before the browser's toggle event arrives, and a block whose event did arrive is remembered while another tile is shown
# not-shown: a real browser and its click and toggle event, for which a stand-in document stands here, the page's own reads that draw it again, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/render.js ] || fail "no page renderer at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14236.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

cat >"$w/check.ts" <<'TS'
import { join } from "node:path";
const [, , repo] = process.argv;

type Block = { dataset: { cat: string }; open: boolean };
let screen = new Map<string, Block>();
const toggled: ((e: { target: Block }) => void)[] = [];
Object.assign(globalThis, { document: {
  querySelector: (sel: string) => screen.get(/^details\[data-cat="([a-z-]+)"\]$/.exec(sel)?.[1] ?? "") ?? null,
  addEventListener: (type: string, fn: (e: { target: Block }) => void) => { if (type === "toggle") toggled.push(fn); },
} });
const { renderConfigure } = await import(join(repo, "scripts/config-ui/public/setup.js"));

const setup = { secrets: [], commit: {}, choices: { forge: { value: "github" }, paths: [{ target: "luna-vault", key: "LUNA_VAULT_PATH", value: null, fallback: "the default folder" }] } };
const draw = (tile = "scope") => {
  const html: string = renderConfigure({ rows: [] }, { tile, setup, state: { plans: {} }, msgs: {}, verify: null });
  screen = new Map([...html.matchAll(/<details class="cat"( open)? data-cat="([a-z-]+)">/g)].map((m) => [m[2], { dataset: { cat: m[2] }, open: Boolean(m[1]) }]));
};
const click = (id: string) => { const b = screen.get(id)!; b.open = !b.open; return b; };
const arrives = (b: Block) => toggled.forEach((fn) => fn({ target: b }));

let bad = 0;
const check = (name: string, ok: boolean) => { console.log(`   ${ok ? "ok  " : "FAIL"} ${name}`); if (!ok) bad++; };

console.log("1. the Configure page is drawn");
draw();
check("Automation starts open and Folders closed", screen.get("automation")?.open === true && screen.get("folders")?.open === false);

console.log("2. Folders is opened by a click, and the page is drawn again before the toggle event");
click("folders");
draw();
check("Folders is still open", screen.get("folders")?.open === true);

console.log("3. Automation is closed by a click, and the page is drawn again before the toggle event");
click("automation");
draw();
check("Automation is still closed", screen.get("automation")?.open === false);

console.log("4. a click whose toggle event arrives, then another tile, then this one again");
draw();
arrives(click("machine"));
draw("tracker");
draw();
check("the opened block is still open", screen.get("machine")?.open === true);
check("a block nobody touched is still closed", screen.get("answers")?.open === false);
process.exit(bad ? 1 : 0);
TS

bun "$w/check.ts" "$repo" 2>"$w/err" || { tail -n 5 "$w/err" >&2; fail "a block did not stay as the click left it"; }
echo "EVIDENCE-CLAIM holds"
