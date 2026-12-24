#!/usr/bin/env bash
# evidence: With a step picked in the Status page's Breakdown view, the board keeps its rows and the list below is split by the same field, in the same order, each group with its name and count, the counts add up to the list's, the cell of the step's column says how many of its tickets are in the step, and what all of a group's tickets share stands once in the list's head.
# verify: fix
# mutate: scripts/config-ui/public/status-breakdown.js::g.append(head);
# not-shown: the look in a real browser, the keyboard, the phone width and what a screen reader says out loud; the config-ui tests read the page's text and names (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
view="$PWD/scripts/config-ui/public/status-breakdown.js"
model="$PWD/scripts/config-ui/tests/fixtures/status-model.json"
[ -f "$view" ] || fail "no Breakdown view at this ref"

d="$(mktemp -d "${TMPDIR:?}/13493.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT

cat > "$d/draw.mjs" <<'EOF'
import { readFileSync } from "node:fs";
const [view, file] = process.argv.slice(2);
class El {
  children = []; dataset = {}; attrs = {}; className = ""; style = { setProperty() {} };
  constructor(tag) { this.tag = tag; }
  append(...kids) { this.children.push(...kids.filter((k) => k !== "")); }
  setAttribute(k, v) { this.attrs[k] = v; }
  set textContent(v) { this.children = [v]; }
  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want) { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  cls(name) { return this.find((e) => e.className === name); }
}
globalThis.document = { createElement: (tag) => new El(tag) };
const { breakdown } = await import(view);
const fixture = JSON.parse(readFileSync(file, "utf8")), base = fixture.model.tickets[1];
// made-up tickets: 1 Highest, 2 High, 3 Medium and 4 Low that need a design
const tickets = ["Highest", "High", "Medium", "Low"].flatMap((priority, i) => Array.from({ length: i + 1 }, (_, n) => ({ ...base, key: `PROJ-${600 + 10 * i + n}`, priority, step: "todo/design" })));
tickets.push({ ...base, key: "PROJ-699", priority: "High", step: "todo/backlog" });
const el = breakdown({ ...fixture.model, tickets, closed: [] }, { by: "prio", step: "todo/design" }, () => {});
const list = el.cls("w21-list")[0];
const high = el.cls("w21-rowg").find((r) => r.dataset.row === "High");
console.log("cell:", high?.find((e) => e.dataset.stage === "todo")[0].textContent ?? "no row");
console.log("rows:", el.cls("w21-rowg").map((r) => r.dataset.row).join(" ") || "none");
console.log("list:", list.cls("w21-cap")[0].children[1], "tickets,", list.cls("w21-tk w21-cols").length, "lines");
console.log("groups:", list.cls("w21-grp").map((g) => {
  const [head] = g.cls("w21-fold");
  return head ? `${head.children.find((c) => c.tag === "b").textContent}${head.find((e) => e.className === "w21-n")[0].textContent}(${g.cls("w21-tk w21-cols").length})` : "unnamed";
}).join(" ") || "none");
console.log("shared:", list.cls("w21-same")[0]?.textContent ?? "nothing");
console.log("rows repeat it:", list.cls("w21-stp").length ? "yes" : "no");
EOF

out="$(node "$d/draw.mjs" "$view" "$model" 2>&1)" || { printf '%s\n' "$out"; fail "the view did not draw"; }
printf '%s\n' "$out"
want='cell: 2 of 3
rows: Highest High Medium Low
list: 10 tickets, 10 lines
groups: Highest1(1) High2(2) Medium3(3) Low4(4)
shared: Needs a design · To Do · Calendar
rows repeat it: no'
[ "$out" = "$want" ] || fail "the picked step's list is not split the way the board is"
echo "EVIDENCE-CLAIM holds"
