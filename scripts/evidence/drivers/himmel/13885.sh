#!/usr/bin/env bash
# verify: feature
# evidence: on a scratch state database the work lists become rows, a second run writes nothing, an ended piece of work closes its row, and a point taken off the operator's list is closed; the model of the Status page, run by Bun (https://bun.com/docs/runtime), then shows exactly the operator's open points, and each open piece of work under who has it or that nobody has
# tools: bun
# mutate: scripts/config-ui/status-work.ts::const kept = (state: string) =>
# not-shown: the live lists and database, the cadence that runs this every 5 minutes, and the page drawn in a browser (the Playwright suite, https://playwright.dev, drives that); the secret scan needs gitleaks on the machine (https://github.com/gitleaks/gitleaks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
command -v gitleaks >/dev/null 2>&1 || { echo "setup: no gitleaks"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
mkdir "$w/home" "$w/lists" || { echo "setup: no scratch directories"; exit 2; }

at() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node "$@"; }
import() { out="$(at scripts/state/import-work.mjs "$w/lists" 2>&1)" || fail "the import ended in an error: $out"; echo "  $out"; }
rows() {
    at scripts/state/himmel-state.mjs row list "{\"type\":\"$1\"}" |
        node -e 'const n = (r) => Number(r.id.split("-")[1]); for (const r of JSON.parse(require("fs").readFileSync(0, "utf8")).sort((a, b) => n(a) - n(b))) console.log(r.body.src + ": " + r.state + (r.owner ? " with " + r.owner : ""))'
}
piece() { printf '{"id":"%s","what":"Piece %s","kind":"work","state":"%s","owner":"%s","waits":"","next":"build it","where":"","ts":1768000000}\n' "$1" "$1" "$2" "$3"; }

[ -f scripts/state/import-work.mjs ] || fail "nothing copies the work lists into the database"
echo '{"ledger":"ledger.jsonl","needs":"needs.md"}' >"$w/lists/work-import.json"
{ piece L1 running builder-1; piece L2 open ''; piece L3 open ''; piece L4 open builder-2; } >"$w/lists/ledger.jsonl"
printf '## Now\n1. **Swap the account.** On both computers.\n2. **Read the text.** Yes or no.\n' >"$w/lists/needs.md"
at scripts/state/himmel-state.mjs enable >/dev/null 2>&1 || { echo "setup: no scratch database"; exit 2; }

echo "first run"
import
[ "$(rows work)" = "ledger:L1: running
ledger:L2: open
ledger:L3: open
ledger:L4: open" ] || fail "the pieces of work are not rows: $(rows work)"
[ "$(rows need)" = "need:Swap the account: open
need:Read the text: open" ] || fail "the operator's points are not rows: $(rows need)"
echo "second run, nothing changed"
import
case "$out" in *", 0 written") ;; *) fail "a second run wrote again" ;; esac

echo "a worker takes one, one ends, one point is taken off the list"
id="$(at scripts/state/himmel-state.mjs row list '{"type":"work"}' | node -e 'console.log(JSON.parse(require("fs").readFileSync(0, "utf8")).find((r) => r.body.src === "ledger:L3").id)')"
at scripts/state/himmel-state.mjs row claim "{\"id\":\"$id\",\"actor\":\"thread-9\",\"role\":\"worker\"}" >/dev/null || fail "the row could not be claimed"
{ piece L1 'done' builder-1; piece L2 open ''; piece L3 'done' ''; piece L4 open builder-2; } >"$w/lists/ledger.jsonl"
printf '## Now\n2. **Read the text.** Yes or no.\n' >"$w/lists/needs.md"
import
rows work; rows need
[ "$(rows work)" = "ledger:L1: done
ledger:L2: open
ledger:L3: claimed with thread-9
ledger:L4: open" ] || fail "an end was not taken over, or a row that a worker took was changed"
[ "$(rows need)" = "need:Swap the account: done
need:Read the text: open" ] || fail "the point that was taken off is not closed"

echo "the Status page's model over the same database"
js="$(cat <<'JS'
const { readDbFacts } = await import(`${process.env.UI}/status-db.ts`), { buildStatus } = await import(`${process.env.UI}/status-model.ts`);
const src = { state: "ok" }, db = readDbFacts(process.env);
const { model } = buildStatus({ jira: null, db, git: null, t3: null, workers: null, promises: null, owed: [{ id: "o1", kind: "step", actor: "operator", key: "PROJ-1", text: "Not on the list", was: [] }], github: null, slug: null,
  sources: Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((k) => [k, src])) }, null, Date.now());
console.log(`needs you: ${model.asks.map((a) => a.text).join(", ")}`);
for (const part of ["running", "waiting", "unstarted", "dropped"]) console.log(`${part}: ${model.work?.[part].map((r) => `${r.text}${r.who ? ` with ${r.who}` : ""}`).join(", ") || "none"}`);
JS
)"
page="$(HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" UI="$PWD/scripts/config-ui" bun -e "$js")" || fail "the page's model could not be run"
echo "$page"
[ "$page" = "needs you: Read the text
running: Piece L3 with thread-9
waiting: none
unstarted: Piece L4 with builder-2
dropped: Piece L2" ] || fail "the page does not show exactly the open points and the open work"
echo "EVIDENCE-CLAIM holds"
