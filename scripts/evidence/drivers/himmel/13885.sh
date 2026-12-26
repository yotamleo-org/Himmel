#!/usr/bin/env bash
# evidence: A list for the operator that cannot be read is not called healthy: after a good import of a finished list, a failed import makes the Status page model say failed and its first view name the unread list, and the next good import takes that back.
# verify: fix
# mutate: scripts/state/import-work.mjs::if (cur?.body.failed) data.failed = '';
# tools: bun
# not-shown: the drawn page in a browser and the lists of a real station; the link to Fleet health and the group numbers, which have their own test rows
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"
w="$(mktemp -d "${TMPDIR:?}/ev-13885.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir -m 700 "$w/home" "$w/lists" || fail "no scratch directory"
repo="$PWD"

state() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node "$repo/scripts/state/$1" "${@:2}"; }

cat >"$w/look.ts" <<'JS' || fail "no reader"
const [repo, dir] = process.argv.slice(2);
const { readDbFacts } = await import(`${repo}/scripts/config-ui/status-db.ts`);
const { buildStatus } = await import(`${repo}/scripts/config-ui/status-model.ts`);
const { nowWords } = await import(`${repo}/scripts/config-ui/public/status-now.js`);
const ids = ["jira", "db", "git", "t3", "workers", "promises", "owed", "github"];
const sources = Object.fromEntries(ids.map((id) => [id, { state: "ok", stale: false }]));
const { openWriter, resolveRoot } = await import(`${repo}/scripts/state/db.mjs`);
const vars = { HIMMEL_STATE_DB_DIR: `${dir}/state`, HIMMEL_TMP_ROOT: dir, HOME: `${dir}/home` };
const keep = openWriter(resolveRoot({ env: vars }).dbPath);
const db = readDbFacts(vars);
keep.close();
const { model } = buildStatus({ jira: null, db, git: new Map(), t3: [], workers: {}, promises: null, owed: [], github: null, sources, slug: "example/repo" }, null, Date.now());
console.log(`${model.owed.state}: ${nowWords(model).you}`);
JS

look() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" bun "$w/look.ts" "$repo" "$w"; }

printf '%s\n' '{"needs":"needs.md"}' >"$w/lists/work-import.json"
printf '# List\n\n## Done\n- the first step\n' >"$w/lists/needs.md"
state himmel-state.mjs enable >/dev/null || fail "the state database cannot be set up"

echo "1. a finished list is imported"
state import-work.mjs "$w/lists" >/dev/null 2>&1 || fail "the good import failed"
out="$(look)" || fail "the page model cannot be built"
echo "   $out"
case "$out" in "ok: "*) ;; *) fail "a list that was read is not called healthy" ;; esac

echo "2. a new point in a form the reader does not know, the import fails"
printf '# List\n\n## Now\nSwap the account\n\n## Done\n- the first step\n' >"$w/lists/needs.md"
state import-work.mjs "$w/lists" >/dev/null 2>&1 && fail "the unreadable list was imported"
out="$(look)" || fail "the page model cannot be built"
echo "   $out"
case "$out" in "failed: Your own list could not be read again"*) ;; *) fail "an unread list is still called healthy" ;; esac

echo "3. the point is written as a point, the import works again"
printf '# List\n\n## Now\n1. **Swap the account**\n\n## Done\n- the first step\n' >"$w/lists/needs.md"
state import-work.mjs "$w/lists" >/dev/null 2>&1 || fail "the good import failed"
out="$(look)" || fail "the page model cannot be built"
echo "   $out"
case "$out" in "ok: "*) ;; *) fail "the mark stays after a good read" ;; esac

echo "EVIDENCE-CLAIM holds"
