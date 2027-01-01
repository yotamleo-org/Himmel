#!/usr/bin/env bash
# evidence: Needs you holds only what the operator has to do: an old Jira copy and an item still being prepared give no line there and stand on the Status view, a ledger this machine never had is named nowhere, a ready item is shown, and a list that was not read never says that nothing needs you (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/config-ui/public/status-notes.js::words.append(make("span", "", text), under);
# tools: bun
# not-shown: the look in a real browser, and the notifications panel, which the config-ui status tests read (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/status-page.js ] || fail "no Status page at this ref"

w="$(mktemp -d "${TMPDIR:?}/13481.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat > "$w/page.mjs" <<'EOF'
const repo = process.argv[2];
class El {
  children = []; dataset = {}; style = { setProperty() {} };
  constructor(tag) { this.tag = tag; }
  append(...kids) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids) { this.children = kids; }
  replaceWith() {}
  setAttribute() {}
  addEventListener() {}
  removeEventListener() {}
  contains() { return false; }
  querySelector() { return null; }
  querySelectorAll() { return []; }
  set textContent(v) { this.children = [v]; }
  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
}
const host = new El("section");
globalThis.document = { createElement: (t) => new El(t), getElementById: () => host, addEventListener() {}, removeEventListener() {}, visibilityState: "visible", activeElement: null };
Object.assign(globalThis, { history: { replaceState() {}, pushState() {} }, localStorage: { getItem: () => null, setItem() {} }, scrollX: 0, scrollY: 0, scrollTo() {}, addEventListener() {}, removeEventListener() {} });
const { statusPage } = await import(`${repo}/scripts/config-ui/public/status-page.js`);
const { default: fixture } = await import(`${repo}/scripts/config-ui/tests/fixtures/status-model.json`);
const jira = { state: "ok", stale: true, at: new Date(Date.now() - 53 * 60_000).toISOString() };
const ready = { id: "o1", key: "PROJ-7", text: "Check the report", due: "2030-01-01", todo: "Open it", why: "It is yours.", covers: [], also: [] };
const base = { ...fixture.model, sources: { ...fixture.model.sources, jira }, asks: [], notes: [], notReady: [{ id: "b", key: "PROJ-8", text: "B", reason: "a step row" }], owed: { state: "absent" } };
const cases = [["quiet", "needs", {}], ["quiet", "breakdown", {}], ["ready", "needs", { asks: [ready] }], ["unread", "needs", { owed: { state: "failed" } }], ["partly", "needs", { owed: { state: "ok", outsideMissing: true } }]];
for (const [name, view, change] of cases) {
  globalThis.location = { hash: `#/status?view=${view}`, pathname: "/", search: "" };
  globalThis.fetch = async (url) => Response.json(String(url).includes("/api/machines") ? { listed: true, machines: [] } : String(url).includes("part=closed") ? fixture.closed : { ...base, ...change });
  const status = statusPage({ token: "t", onNeeds() {} }), unmount = status.mount();
  await status.load();
  const text = host.textContent, says = (words) => (text.includes(words) ? "yes" : "no");
  console.log(`${name} ${view}: copy age ${says("The Jira copy is 53 minutes old")}, ledger ${says("no owed ledger")}, not ready ${says("is not ready")}, card ${says("Check the report")}, nothing needs you ${says("Nothing needs you")}, unread ${says("See Fleet health")}`);
  unmount();
}
process.exit(0);
EOF
seen="$(bun "$w/page.mjs" "$PWD")" || fail "the Status page did not run"
echo "$seen"
[ "$seen" = "quiet needs: copy age no, ledger no, not ready no, card no, nothing needs you yes, unread no
quiet breakdown: copy age yes, ledger no, not ready yes, card no, nothing needs you no, unread no
ready needs: copy age no, ledger no, not ready no, card yes, nothing needs you no, unread no
unread needs: copy age no, ledger no, not ready no, card no, nothing needs you no, unread yes
partly needs: copy age no, ledger no, not ready no, card no, nothing needs you no, unread yes" ] || fail "Needs you says more than the operator has to do, hides an unread list, or the Status view lost a line"
echo "EVIDENCE-CLAIM holds"
