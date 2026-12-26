#!/usr/bin/env bash
# evidence: the state feed asks GitHub for the open pull requests without their checks and merge state, asks a failed question once more within the run, feeds read-ok 0 and no rows when both fail, and rings only after three runs in a row without an answer, once, with cause and age.
# verify: fix
# mutate: scripts/state/state-feed-cadence.sh::[ "$n" -ge "$after" ] || return 0
# not-shown: the live GitHub API, the state database and the Status page; a gh stand-in answers through the real gh-read.sh, see https://github.com/yotamleo-org/Himmel
# shellcheck disable=SC2016,SC2329
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cad="$PWD/scripts/state/state-feed-cadence.sh"
[ -f "$cad" ] || fail "no state-feed-cadence.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-14226.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/stub" "$w/noenv"

gh() {
    local n
    echo "$*" >>"$W/gh.calls"
    n="$(wc -l <"$W/gh.calls")"
    case "$(sed -n "$((n))p" "$W/gh.plan")" in
        cut) echo "unexpected end of JSON input" >&2; return 1 ;;
        504) echo "HTTP 504: 504 Gateway Timeout (https://api.github.com/graphql)" >&2; return 1 ;;
    esac
    while [ $# -gt 0 ]; do [ "$1" != --jq ] || break; shift; done
    jq -r "$2" "$W/gh.json"
}
notify() { printf '%s %s\n' "$HIMMEL_ALERT_KIND" "$1" >>"$W/sent"; }
export W="$w"
export -f gh notify
printf '#!/usr/bin/env bash\necho "$*" >"%s/observe.args"\ncat >"%s/observe.stdin"\n' "$w" "$w" > "$w/stub/observe"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/stub/ok"
printf 'console.log("stub");\n' > "$w/stub/alert.ts"
printf 'process.exit(0);\n' > "$w/stub/import.js"
jq -n '[range(1; 101) | {number: ., headRefName: "feat/b\(.)", isDraft: false, author: {login: "bot"}, isCrossRepository: false, updatedAt: "2026-12-22T10:00:00Z", headRefOid: ("a" * 40), createdAt: "2026-12-22T09:00:00Z"}]' > "$w/gh.json" || fail "no fixture"

export HOME="$w/home" GH_READ_TIMEOUT=0 GH_READ_ENV_ROOT="$w/noenv" GH_READ_QUIET=1 STATE_FEED_STATE_DIR="$w/state" STATE_FEED_RUNNER_DIR="$w/runner" \
    STATE_FEED_OBSERVE="$w/stub/observe" STATE_FEED_HOLD_RELEASE="$w/stub/ok" STATE_FEED_LINE_PASS="$w/stub/ok" STATE_FEED_RESET_ALERT="$w/stub/alert.ts" \
    STATE_FEED_IMPORT_WORK="$w/stub/import.js" STATE_FEED_WORK_DIR="$w" STATE_FEED_MIGRATE_SWITCH="$w/no-switch" \
    CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/sent-marks" CADENCE_ALERT_SEND_CMD=notify
unset STATE_FEED_GH_READ STATE_FEED_DOC STATE_FEED_ALARM_AFTER
: > "$w/sent"

feed() {
    : > "$w/gh.calls"; printf '%s\n' "$@" > "$w/gh.plan"
    bash "$cad" run --repo "$w" > "$w/run.out" 2>&1
}

for first in cut 504; do
    feed "$first" ok || fail "a $first answer followed by a good one failed the run"
    [ "$(grep -c . "$w/observe.stdin")" = 100 ] || fail "the second try after a $first answer did not feed 100 rows"
    grep -q -- "--read-ok 1" "$w/observe.args" || fail "observe was not told the read worked"
done
[ ! -s "$w/sent" ] || fail "a miss repaired by the second try rang"
echo "1. a cut-off answer and a 504, each followed by a good second try: 100 rows, no alarm"

grep -qE "statusCheckRollup|mergeable|labels" "$w/gh.calls" && fail "the question still asks for checks, merge state or labels"
echo "2. the question carries no checks, merge state or labels"

feed cut cut && fail "two bad answers passed the run"
grep -q -- "--read-ok 0" "$w/observe.args" || fail "observe was not told the read failed"
grep -q . "$w/observe.stdin" && fail "a failed read still fed rows"
[ ! -s "$w/sent" ] || fail "the first miss rang"
feed 504 504
[ ! -s "$w/sent" ] || fail "the second miss rang"
feed cut 504
[ "$(wc -l < "$w/sent")" -eq 1 ] || fail "the third miss in a row did not ring once"
grep -q "^cadence:state-feed state-feed-read: " "$w/sent" || fail "the alarm has no listed message kind"
grep -q "3 runs in a row without one, last good answer [0-9]* min ago; last error: HTTP 504" "$w/sent" || fail "the alarm names no cause or age"
feed cut cut
[ "$(wc -l < "$w/sent")" -eq 1 ] || fail "the alarm rang twice"
echo "3. third miss in a row rings once with cause and age; the fourth is quiet"

feed ok || fail "a good run failed"
feed cut cut; feed cut cut; feed cut cut
[ "$(wc -l < "$w/sent")" -eq 2 ] || fail "the good run did not clear the alarm"
echo "4. a good run clears the alarm and the count starts again"

echo "EVIDENCE-CLAIM holds"
exit 0
