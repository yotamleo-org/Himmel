#!/usr/bin/env bash
# evidence: Status asks again when remounted with an unfinished answer and retries after two seconds while the read is pending.
# verify: fix
# mutate: scripts/config-ui/public/status-page.js::if (answer.owed?.reading) load();
# tools: bun
# not-shown: a real browser and server. The page runs under Bun with a stand-in document, timer and responses (https://bun.sh).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14259.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

cat >"$w/scene.mjs" <<'EOF'
const root = process.env.SCENE_ROOT;
const { statusPage } = await import(`${root}/scripts/config-ui/public/status-page.js`);
const fixture = await Bun.file(`${root}/scripts/config-ui/tests/fixtures/status-model.json`).json();
class El {
  children = []; dataset = {}; attrs = {}; className = ""; style = { setProperty() {} };
  append(...kids) { this.children.push(...kids); }
  replaceChildren(...kids) { this.children = kids; }
  setAttribute(k, v) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1); }
  set textContent(v) { this.children = [v]; }
  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  addEventListener() {}
  removeEventListener() {}
  contains() { return false; }
  querySelector() { return null; }
  querySelectorAll() { return []; }
}
const host = new El();
let reads = 0;
const retries = [], wait = globalThis.setTimeout;
Object.assign(globalThis, {
  location: { hash: "#/status?view=needs&v=v0.9.1", pathname: "/", search: "" },
  history: { replaceState() {}, pushState() {} },
  localStorage: { getItem: () => null, setItem() {} },
  scrollX: 0, scrollY: 0, scrollTo() {}, addEventListener() {}, removeEventListener() {},
  document: { createElement: () => new El(), getElementById: () => host, addEventListener() {}, removeEventListener() {}, visibilityState: "visible", activeElement: null },
  fetch: async (url) => {
    if (url.includes("part=closed")) return Response.json(fixture.closed);
    reads++;
    return Response.json({ ...fixture.model, owed: { state: "ok", reading: ["github"] } });
  },
  setTimeout: (fn, ms) => (ms === 2000 ? retries.push(fn) : wait(fn, ms)),
});
const status = statusPage({ token: "t", onNeeds() {} });
let unmount = status.mount();
await status.load();
unmount();
retries.length = 0;
const first = reads;
unmount = status.mount();
const remounted = reads; // counted before any load() of this script
console.log(`reads before the remount: ${first}, after it: ${remounted}`);
if (remounted === first) process.exit(1);
await status.load();
const scheduled = retries.length;
console.log(`retries set: ${scheduled}`);
if (scheduled) retries.pop()();
console.log(`reads after the retry ran: ${reads}`);
unmount();
process.exit(scheduled === 1 && reads > remounted ? 0 : 1);
EOF

SCENE_ROOT="$tree" bun "$w/scene.mjs" || fail "a remount with a pending answer did not ask again and retry"
echo "EVIDENCE-CLAIM holds"
