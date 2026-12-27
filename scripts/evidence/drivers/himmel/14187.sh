#!/usr/bin/env bash
# verify: feature
# evidence: on a scratch state database the pieces of a made-up audit and the work rows that name them are copied in, and the model of the Status page, run by Bun (https://bun.com/docs/runtime), gives every piece that was worth something exactly one state: nobody, being worked on, waits, part on main, on main or let go; a name beside a piece and a row that only mentions it take it out of nothing
# tools: bun
# mutate: scripts/config-ui/public/status-dropped.js::const shown = once(pieces.filter
# not-shown: the live audit and work list, the cadence that copies them every 5 minutes, and the section in a real browser with its looks, search and filters (the Playwright suite, https://playwright.dev, drives that); here its rows are drawn on a stand-in document; the secret scan needs gitleaks on the machine (https://github.com/gitleaks/gitleaks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
command -v gitleaks >/dev/null 2>&1 || { echo "setup: no gitleaks"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
a=2030-01-01-made-up
mkdir "$w/home" "$w/lists" "$w/lists/$a" || { echo "setup: no scratch directories"; exit 2; }

at() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node "$@"; }
line() { printf '%s\t%s\tTo Do\t%s\t3\n' "$1" "Piece $1" "$2"; }
row() { printf '{"id":"%s","what":"Row %s","kind":"work","state":"%s","owner":"%s","waits":"%s","next":"%s","where":"%s","main":"%s","piece":"%s","ts":1768000000}\n' "$1" "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8"; }

{
    printf 'ticket or key\twhat it is\tticket status\tword\tworth 1-5\n'
    for k in K1 K2 K3 K4 K5 K6 K7 K8; do line "$k" OPEN; done
    line K9 'LET GO: nobody needs it'
} >"$w/lists/$a/all.tsv"
{
    row L2 running builder-1 '' '' '' '' "$a#K2"
    row L3 waiting builder-2 'the palette' '' '' '' "$a#K3"
    row L4 running builder-3 '' '' '' part "$a#K4"
    row L5 'done' '' '' 'merged as PR 12' '' '' "$a#K5"
    row L6 letgo '' '' 'the phone does it' '' '' "$a#K6"
    row L7 open builder-9 '' '' '' '' "$a#K7"
    row L8 running builder-4 '' "see $a#K8" K8 '' ''
} >"$w/lists/ledger.jsonl"
printf '{"ledger":"ledger.jsonl","audits":["%s/all.tsv"]}\n' "$a" >"$w/lists/work-import.json"
at scripts/state/himmel-state.mjs enable >/dev/null 2>&1 || { echo "setup: no scratch database"; exit 2; }

echo "first run"
out="$(at scripts/state/import-work.mjs "$w/lists" 2>&1)" || { echo "$out"; fail "the import ended in an error"; }
echo "  $out"
echo "second run, nothing changed"
out="$(at scripts/state/import-work.mjs "$w/lists" 2>&1)" || { echo "$out"; fail "the second import ended in an error"; }
echo "  $out"
case "$out" in *", 0 written") ;; *) fail "a second run wrote again" ;; esac

echo "the Status page's model over the same database, and the section drawn from it on a stand-in document"
js="$(cat <<'JS'
const { readDbFacts } = await import(`${process.env.UI}/status-db.ts`), { workOf } = await import(`${process.env.UI}/status-work.ts`);
const work = workOf(readDbFacts(process.env).rows, [], (s) => s, Date.now()), { audit } = work;
if (!audit) throw new Error("the model holds no audit");
for (const p of [...audit.pieces].sort((a, b) => a.key.localeCompare(b.key))) console.log(`${p.key}: ${p.state}${p.note ? ` (${p.note})` : ""}`);
console.log(`pieces: ${audit.pieces.length}, missing: ${audit.missing}`);
globalThis.document = { createElement: () => ({ dataset: {}, kids: [], append(...kids) { this.kids.push(...kids); }, setAttribute() {} }) };
const { droppedBlock } = await import(`${process.env.UI}/public/status-dropped.js`);
const drawn = [], walk = (e) => { if (e?.dataset?.work) drawn.push(`drawn ${e.dataset.work.split("#")[1]}: ${e.dataset.state}`); e?.kids?.forEach(walk); };
walk(droppedBlock(work, { all: "pieces" }, () => {}, Date.now()));
console.log(drawn.sort().join("\n"));
JS
)"
page="$(HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" UI="$PWD/scripts/config-ui" bun -e "$js" 2>&1)" || { printf '%s\n' "$page" | grep -m 3 -E '[Ee]rror: '; fail "the page's model has no section for the audit"; }
echo "$page"
[ "$page" = "K1: nobody
K2: working
K3: waits
K4: part
K5: main (PR #12)
K6: letgo (the phone does it)
K7: nobody
K8: nobody
pieces: 8, missing: 0
drawn K1: nobody
drawn K2: working
drawn K3: waits
drawn K4: part
drawn K5: main
drawn K7: nobody
drawn K8: nobody" ] || fail "a piece does not have the one state its row gives it"
echo "EVIDENCE-CLAIM holds"
