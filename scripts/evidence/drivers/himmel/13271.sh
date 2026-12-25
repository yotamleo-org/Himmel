#!/usr/bin/env bash
# verify: fix
# mutate: scripts/config-ui/public/status-notes.js::if (!saved) words.push(make("p", "", UNSAVED));
# tools: bun, jq
# evidence: the bell panel, drawn by its own module under Bun (https://bun.com), says when the browser cannot keep that an item was seen; a path with a space in a folder name is shown as (file) whole; and the ask drift check stops at a ledger line without a text id
# not-shown: the look in a real browser and the redraw after midnight, which the config-ui status tests read (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/public/status-notes.js ] || fail "no bell panel at this ref"
command -v bun >/dev/null 2>&1 || fail "no bun"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13271.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

cat >"$w/check.mjs" <<'EOF'
const repo = process.argv[2];
class El {
  children = []; dataset = {};
  constructor(tag) { this.tag = tag; }
  append(...kids) { this.children.push(...kids); }
  replaceChildren(...kids) { this.children = kids; }
  setAttribute() {}
  set textContent(v) { this.children = [v]; }
  get textContent() { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
  find(tag) { return this.tag === tag ? this : this.children.map((c) => (typeof c === "string" ? null : c.find(tag))).find(Boolean) ?? null; }
}
globalThis.document = { createElement: (t) => new El(t) };
const { bellPanel } = await import(`${repo}/scripts/config-ui/public/status-notes.js`);
const { noPaths } = await import(`${repo}/scripts/config-ui/status-reader.ts`);
const ask = { id: "o1", key: "PROJ-7", text: "Check the report", due: "2030-01-01", todo: "Open it", why: "It is yours.", covers: [], also: [] };
const blocked = { getItem: () => null, setItem: () => { throw new Error("storage is blocked"); } };
const panel = bellPanel({ asks: [ask], notReady: [], notes: [], owed: { state: "ok" } }, blocked, () => {});
panel.find("button").onclick();
console.log(`unsaved said: ${panel.textContent.includes("could not save") ? "yes" : "no"}`);
console.log(noPaths("Read /tmp/My Docs/a.pdf now"));
process.exit(0);
EOF
seen="$(bun "$w/check.mjs" "$repo")" || fail "the panel or the reader did not load"
echo "$seen"
[ "$seen" = "unsaved said: yes
Read (file) now" ] || fail "the panel keeps silent about an unsaved item, or part of a path is shown"

printf '%s\n' '# chief' >"$w/doc.md"
printf '%s\n' '{"op":"add","kind":"step","actor":"operator","text":"t"}' >"$w/owed.jsonl"
out="$(bash scripts/handover/chief-kit/waiting-ask-drift.sh --doc "$w/doc.md" --bucket "$w" 2>"$w/err")"
rc=$?
echo "ask drift over a row without an id: exit $rc"
{ [ "$rc" -eq 2 ] && [ -z "$out" ]; } || fail "a ledger line without a text id is read as sound"
grep -q "line 1 is unreadable" "$w/err" || fail "the drift check does not name the line"
echo "EVIDENCE-CLAIM holds"
