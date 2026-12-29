#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/public/shift.js::unread || none("Nothing carried over.")
# tools: bun
# evidence: a shift cut by the real config UI server (Bun, https://bun.com/docs/api/http) over a damaged T3 store is recorded as unread and its closed page, drawn by its own renderer, says the running agents could not be read and never "Nothing carried over"; with no T3 store the page still says "Nothing carried over"
# not-shown: the page in a browser, which needs Playwright (https://playwright.dev), the live T3 store of a station, and the command-line poll
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/shift.ts ] || fail "no Shift reader at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13225.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
chmod 700 "$w"

cat >"$w/check.ts" <<'TS'
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
const [, , w, repo] = process.argv;
const { startServer } = await import(join(repo, "scripts/config-ui/server.ts"));
const { renderShift } = await import(join(repo, "scripts/config-ui/public/shift.js"));

let bad = 0;
const check = (name: string, ok: boolean) => { console.log(`   ${ok ? "ok  " : "FAIL"} ${name}`); if (!ok) bad++; };
writeFileSync(join(w, "gh.sh"), "#!/bin/sh\necho '[]'\n", { mode: 0o755 });

async function cutPage(name: string, damaged: boolean) {
  const d = join(w, name), root = join(d, "root"), home = join(d, "home"), file = join(d, "shifts.jsonl");
  const store = join(home, ".t3", "userdata"), lock = join(root, ".locks", "queue", "acme__himmel__PROJ-9-w.lock");
  for (const p of [store, lock]) mkdirSync(p, { recursive: true });
  if (damaged) writeFileSync(join(store, "statev2.sqlite"), "not a database");
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(root, "user", "himmel", "PROJ-9-w.md"), heartbeat: new Date().toISOString() }));
  writeFileSync(`${file}.state.json`, JSON.stringify({ open: { opened: Date.now() - 30 * 3_600_000, lastHeld: Date.now(), buckets: ["himmel"], offsetMin: 0 }, closedAt: null }));
  const session = "e".repeat(64);
  const s = startServer({ onIdle: () => {}, port: 0, token: session, env: { PATH: process.env.PATH, NODE_ENV: "test", TZ: process.env.TZ, HOME: home, HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: join(w, "gh.sh"), CONFIG_UI_IDLE_MS: "60000" } });
  try {
    const get = async (q: string): Promise<any> => (await fetch(`http://127.0.0.1:${s.port}/api/shift${q}`, { headers: { "X-Himmel-Token": session } })).json();
    await get("");
    const cut = readFileSync(file, "utf8").trim().split("\n").map((l) => JSON.parse(l)).filter((r) => r.why === "cut").at(-1);
    check(`${name}: the poll closed a shift at the cut`, !!cut);
    if (!cut) return "";
    return renderShift(await get(`?id=${encodeURIComponent(cut.id)}`), {}) as string;
  } finally {
    s.stop();
  }
}

const unread = await cutPage("damaged store", true);
check("the closed page says the running agents could not be read", unread.includes("could not be read at the cut"));
check("the closed page does not say nothing was carried", !unread.includes("Nothing carried over"));
check("the Carried tile shows no count", /Carried<\/span><span class="num">\?<\/span>/.test(unread));
const none = await cutPage("no store", false);
check("with no T3 store the closed page says nothing was carried", none.includes("Nothing carried over."));
check("with no T3 store nothing is called unread", !none.includes("could not be read at the cut"));
process.exit(bad ? 1 : 0);
TS

echo "A shift open for 30 hours with one worker lock, polled once: over a damaged T3 store, then with none"
TZ=Europe/Berlin bun "$w/check.ts" "$w" "$repo" 2>"$w/err"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || { cat "$w/err"; fail "the closed shift did not say whether the running agents could be read"; }
echo "EVIDENCE-CLAIM holds"
