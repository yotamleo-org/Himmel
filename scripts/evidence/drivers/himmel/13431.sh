#!/usr/bin/env bash
# evidence: the state feed writes one count of the running version an hour from the local Jira copy, the database reads the points back, a copy three hours old gives none, and the old trend file imports once.
# verify: feature
# mutate: scripts/state/version-count.ts::if (!(at - Date.parse(lastSync!) <= LIMIT_MS)) none(`the Jira copy is older than two hours (last sync ${lastSync})`);
# not-shown: the live state database and Jira copy, the import of the real trend file, two points on the live computer, and macOS (https://www.sqlite.org/wal.html)
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
grep -qF "'version.count'" scripts/state/reducers.mjs || fail "no event kind holds a version count"
for t in node bun timeout; do command -v "$t" >/dev/null 2>&1 || fail "$t is missing"; done

w="$(mktemp -d "${TMPDIR:?}/ev-13431.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -m 700 "$w/home" "$w/mirror" "$w/stub" || fail "no fixture directories"
ticket() { printf -- '---\nkey: %s\nstatus: "%s"\nstatusCategory: "%s"\nfixVersions: ["v1.1.3"]\nlabels: []\n---\n# %s: made-up ticket\n' "$1" "$2" "$3" "$1" > "$w/mirror/$1.md"; }
ticket PROJ-1 "Done" "Done"
ticket PROJ-2 "To Do" "To Do"
ticket PROJ-3 "In Progress" "In Progress"
ticket PROJ-4 "Won't Do" "Done"
printf 'v1.1.3\tfalse\t\n' > "$w/mirror.versions.tsv"
printf '{"project":"PROJ","lastSync":"2026-12-01T09:30:00.000Z"}' > "$w/mirror/.cursor.json"
for s in gh-read hold notify; do printf '#!/usr/bin/env bash\nexit 0\n' > "$w/stub/$s"; done
printf '#!/usr/bin/env bash\ncat >/dev/null\n' > "$w/stub/observe"
: > "$w/stub/alert.ts"
: > "$w/stub/import-work.mjs"
chmod +x "$w"/stub/*

export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" JIRA_PROJECT_KEY="PROJ" HIMMEL_JIRA_MIRROR="$w/mirror"
export STATE_FEED_GH_READ="$w/stub/gh-read" STATE_FEED_OBSERVE="$w/stub/observe" STATE_FEED_HOLD_RELEASE="$w/stub/hold" STATE_FEED_RESET_ALERT="$w/stub/alert.ts"
export STATE_FEED_WORK_DIR="$w" STATE_FEED_IMPORT_WORK="$w/stub/import-work.mjs" STATE_FEED_LINE_PASS="$w/stub/hold" STATE_FEED_DIGEST="$w/stub/alert.ts"
export CADENCE_ALERT_FILE="$w/alerts" CADENCE_ALERT_DEDUPE_DIR="$w/sent" CADENCE_ALERT_SEND_CMD="$w/stub/notify"
unset STATE_FEED_MIRROR_DIR STATE_FEED_STATE_DIR STATE_FEED_DOC
cli() { node scripts/state/himmel-state.mjs "$@"; }
feed() { HIMMEL_STATE_NOW="$1" bash scripts/state/state-feed-cadence.sh run --repo "$w" 2>&1; }
points() { cli version-count list v1.1.3 | node -e 'for (const p of JSON.parse(require("fs").readFileSync(0, "utf8"))) console.log(p.at, p.came_in, p.done, p.open, p.source)'; }

cli enable >/dev/null || fail "the state database could not be enabled"

echo "1. two feed runs in one hour, then one in the next hour"
for at in 05 10; do feed "2026-12-01T10:$at:00.000Z" >/dev/null || fail "the feed run at 10:$at failed"; done
feed "2026-12-01T11:00:00.000Z" >/dev/null || fail "the feed run at 11:00 failed"
points
[ "$(points)" = "$(printf '2026-12-01T10:05:00.000Z 3 1 2 jira-mirror\n2026-12-01T11:00:00.000Z 3 1 2 jira-mirror')" ] || fail "the feed did not write one point an hour with 3 came in, 1 done, 2 open"

echo "2. the copy is now more than two hours old"
log="$(feed "2026-12-01T12:35:00.000Z")" || fail "the feed run with an old copy failed"
printf '%s\n' "$log" | grep -F 'no version count' || fail "the log does not say why no point was written"
[ "$(points | wc -l)" -eq 2 ] || fail "a copy three hours old gave a point"

echo "3. the old trend file, imported twice"
printf 'at_utc\tcame_in\tdone\topen\n2026-11-21 21:05\t287\t2\t285\n2026-11-21 21:08\t287\t3\t284\n' > "$w/history.tsv"
for n in 2 0; do
    out="$(cli version-count import v1.1.3 "$w/history.tsv")" || fail "the import failed"
    echo "   $out"
    [ "$out" = "{\"lines\":2,\"added\":$n}" ] || fail "the import did not add $n points"
done
[ "$(points | head -1)" = "2026-11-21T21:05:00.000Z 287 2 285 trend-file" ] || fail "the imported points are not first in time order"
echo "EVIDENCE-CLAIM holds"
