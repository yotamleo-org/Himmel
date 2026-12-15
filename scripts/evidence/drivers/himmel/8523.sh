#!/usr/bin/env bash
# evidence: a changed st_dev with the same inode no longer breaks the status-log cursor while a replaced file still does, a retired scope no longer counts in shadow-status departures, a transaction reports its lock, body and commit time, and one classify run of 12 tickets makes at most its search budget of GitHub searches, none for a ticket that stops at an earlier gate, holding the rest back as BLOCKED until the next runs have cached them.
# not-shown: a real btrfs reboot (st_dev is changed through the fstat hook), the live station database, the 7 clean day soak, the live Jira and GitHub reads (stand-in commands answer) and the 2 s observe.sh bound, which test-state-observe-foreground.sh covers
# not-shown: the tick-pool-stale HOME isolation and the listings moved ahead of the write transaction, each checked by its own suite
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="${TMPDIR:?}/ev-8523.$$"
mkdir -m 700 "$w" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -m 700 "$w/db" "$w/home" "$w/fake" "$w/state" "$w/mirror" || fail "setup: directories"

cat > "$w/run.mjs" <<'EOF'
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const [src, w] = process.argv.slice(2);
const load = (f) => import(pathToFileURL(path.join(src, 'scripts/state', f)).href);
const M = await load('db.mjs');
const I = await load('ingest.mjs');
const S = await load('shadow.mjs');
M.hooks.home = () => path.join(w, 'fake');
M.resolveRoot({ create: true });
const db = M.openWriter(path.join(w, 'db', 'evidence.db'), { create: true });
M.migrate(db);
const ev = (kind, subject, body) => ({ kind, subject, actor: 'evidence', actor_role: 'system', trust: 'system', source: 'evidence', body });
const life = (build) => M.transact(db, build, { lifecycle: true });
life((tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [{ scope: 'status-log', class: 'd' }] })));

const log = path.join(w, 'state', 'status-events.jsonl');
const line = (t) => `${JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'other', ticket: t })}\n`;
const reasons = () => db.prepare("SELECT body FROM events WHERE kind='ingest.discontinuity'").all().map((r) => JSON.parse(r.body).reason);
const ingest = () => I.run({ db, root: path.join(w, 'db') });
const bad = [];

fs.writeFileSync(log, line('A-1'), { mode: 0o600 });
ingest();
const fstat = M.hooks.fstat;
M.hooks.fstat = (fd) => { const st = fstat(fd); st.dev += 1; return st; };
fs.appendFileSync(log, line('A-2'));
ingest();
console.log(`1. st_dev changed, inode and prefix unchanged: breaks=[${reasons()}] (want none)`);
if (reasons().length) bad.push('dev-change-breaks-cursor');
M.hooks.fstat = fstat;

const bytes = fs.readFileSync(log);
fs.renameSync(log, `${log}.old`);
fs.writeFileSync(log, bytes, { mode: 0o600 });
ingest();
console.log(`2. file replaced by a same-content copy: breaks=[${reasons()}] (want replaced)`);
if (!reasons().includes('replaced')) bad.push('replacement-missed');

life((tx) => {
  for (const [doc, dep] of [['/a/live.md', { other: 2 }], ['/a/gone.md', { other: 20 }]]) {
    tx.append(ev('shadow.scope-add', `queue:${doc}`, { scope: `queue:${doc}`, class: 'a', reason: 'observed' }));
    tx.cache('INSERT INTO cache_meta(key,value) VALUES (?,?)', [`dep:queue:${doc}`, JSON.stringify(dep)]);
  }
  tx.append(ev('shadow.scope-retire', 'queue:/a/gone.md', { scope: 'queue:/a/gone.md', reason: 'chief ended' }));
});
const dep = S.status(db, M.now(), path.join(w, 'db', 'spool')).departures;
console.log(`3. departures with one scope retired: ${JSON.stringify(dep)} (want {"other":2})`);
if (dep.other !== 2) bad.push('retired-scope-counted');

const r = life((tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('t','x')"));
const split = ['lockMs', 'bodyMs', 'commitMs'].filter((k) => typeof r[k] === 'number');
console.log(`4. transaction timing parts reported: ${split.join(' ') || 'none'} (want lockMs bodyMs commitMs)`);
if (split.length !== 3) bad.push('no-timing-split');

console.log('');
console.log(bad.length ? `EVIDENCE-CLAIM fails: ${bad.join(' ')}` : 'EVIDENCE-CLAIM holds');
process.exit(bad.length ? 1 : 0);
EOF

env -u HIMMEL_STATE_NOW -u HIMMEL_STATE_MONO \
    HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/db" TICKET_STATUS_STATE_DIR="$w/state" HIMMEL_JIRA_MIRROR="$w/mirror" \
    node --no-warnings "$w/run.mjs" "$src" "$w" > "$w/state.out"
state_rc=$?
state_bad="$(sed -n 's/^EVIDENCE-CLAIM fails: //p' "$w/state.out")"
grep -v '^EVIDENCE-CLAIM' "$w/state.out" | sed '${/^$/d;}'

mkdir -m 700 "$w/cr" "$w/cr/scripts" "$w/cr/scripts/lanes" "$w/cr/scripts/ci" "$w/cache" "$w/bin" || fail "setup: classify directories"
for f in cloud-route.mjs git-clean.mjs cloud-capabilities.json; do cp "$src/scripts/lanes/$f" "$w/cr/scripts/lanes/$f" || fail "setup: $f"; done
cp "$src/scripts/ci/ci-trust-paths.txt" "$w/cr/scripts/ci/" || fail "setup: trust paths"
: > "$w/cr/scripts/lanes/example.sh"
keys=()
for i in 0 1 2 3 4 5 6 7 8 9 10 11; do keys+=("ACME-$((9100 + i))"); done
git -C "$w/cr" init -q -b main 2> /dev/null || fail "setup: git init"
git -C "$w/cr" add scripts 2> /dev/null
for k in "${keys[@]}"; do
    git -C "$w/cr" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m "fix(x): [$k] a slice" 2> /dev/null || fail "setup: commit $k"
done
shebang='#!/usr/bin/env bash'
{
    printf '%s\n' "$shebang"
    cat <<'EOF'
printf '\036batch\n'
for k in "${@:2}"; do
    n="${k#ACME-}"
    case "$n" in
        910[0-7]) t='Edit scripts/lanes/example.sh.' ;;
        9108 | 9109) t='Edit scripts/hooks/x.sh.' ;;
        *) t='No file named here.' ;;
    esac
    b="$k"$'\t'"Task"$'\t'"To Do"$'\t'"t $k"$'\n\n'"$t"$'\n'
    printf '\036%s %s\n' "$k" "${#b}"
    printf '%s' "$b"
done
EOF
} > "$w/bin/jira"
{
    printf '%s\n' "$shebang"
    cat <<'EOF'
printf '%s\n' "$*" >> "$GH_LOG"
printf '[]\n'
EOF
} > "$w/bin/gh"
chmod 700 "$w/bin/jira" "$w/bin/gh"
classify() {
    env CLOUD_ROUTE_JIRA_CMD="$w/bin/jira" CLOUD_ROUTE_GH_CMD="$w/bin/gh" GH_LOG="$w/gh.log" CLOUD_ROUTE_GIT_DIR="$w/cr" CLOUD_ROUTE_MAIN_REF=main \
        CLOUD_ROUTE_CACHE_DIR="$w/cache" CLOUD_ROUTE_SEARCH_TTL=600 CLOUD_ROUTE_SEARCH_BUDGET=3 HOME="$w/home" \
        node "$w/cr/scripts/lanes/cloud-route.mjs" --classify-only --bucket "$w/bucket" --chief AD "${keys[@]}" 2> "$w/classify.err"
}
tab="$(printf '\t')"
searches() { grep -c 'in:title,body' "$w/gh.log" 2> /dev/null || true; }

cr_bad=""
: > "$w/gh.log"
classify > "$w/run1.out" || cr_bad="$cr_bad classify-run1-failed"
n1="$(searches)"
echo "5. one run of 12 tickets, a budget of 3 searches: $n1 GitHub searches (want 3 or fewer)"
[ "$n1" -le 3 ] || cr_bad="$cr_bad classify-searches-every-ticket"

wasted="$(grep -cE 'ACME-(9108|9109|911[01]) in:title' "$w/gh.log" 2> /dev/null || true)"
echo "6. searches spent on the 4 tickets that stop at the hook or no-file gate: $wasted (want 0)"
[ "$wasted" -eq 0 ] || cr_bad="$cr_bad searches-spent-before-the-gate"

deferred="$(grep -cE "^ACME-91[0-9][0-9]$tab"'BLOCKED'"$tab"'merged-PR search for [^ ]+ deferred' "$w/run1.out" 2> /dev/null || true)"
echo "7. tickets past the budget held back as BLOCKED, never CLOUD-OK on an unsearched list: $deferred (want 5)"
[ "$deferred" -eq 5 ] || cr_bad="$cr_bad past-budget-not-blocked"

: > "$w/gh.log"
classify > "$w/run2.out" || cr_bad="$cr_bad classify-run2-failed"
classify > "$w/run3.out" || cr_bad="$cr_bad classify-run3-failed"
classify > "$w/run4.out" || cr_bad="$cr_bad classify-run4-failed"
n234="$(searches)"
ok_final="$(grep -cE "^ACME-91[0-9][0-9]$tab"'CLOUD-OK' "$w/run4.out" 2> /dev/null || true)"
echo "8. three more runs: $n234 further searches (want 5), then $ok_final of 8 file-naming tickets CLOUD-OK (want 8)"
[ "$n234" -eq 5 ] && [ "$ok_final" -eq 8 ] || cr_bad="$cr_bad budget-never-settles"

echo ''
all_bad="$(printf '%s %s' "$state_bad" "$cr_bad" | tr -s ' ' | sed 's/^ //;s/ $//')"
if [ "$state_rc" -ne 0 ] && [ -z "$state_bad" ]; then all_bad="state-checks-crashed $all_bad"; fi
if [ -n "$all_bad" ]; then
    echo "EVIDENCE-CLAIM fails: $all_bad"
    exit 1
fi
echo 'EVIDENCE-CLAIM holds'
