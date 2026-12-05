#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROWS="$HERE/t3-fail-rows.sh"
command -v jq >/dev/null 2>&1 || { echo "skip - test-t3-fail-rows.sh: needs jq"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "skip - test-t3-fail-rows.sh: needs python3"; exit 0; }

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
T="$(cd "$T" && pwd)"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; rm -rf "$T"' EXIT
KP=HIMMEL
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: want [$2] got [$3]"; fails=$((fails+1)); fi
}
listing() {
    local f out=""
    for f in "$T"/state/*; do
        [ -e "$f" ] && out="$out${out:+,}${f##*/}"
    done
    printf '%s' "$out"
}
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$KP-$1" "$2" "$3" "$4" "$5" "${6:--}"; }

cat > "$T/build.py" <<'PY'
import json
import sqlite3
import sys
from urllib.parse import quote

db = sqlite3.connect(sys.argv[1])
kp = sys.argv[2]
db.execute("PRAGMA journal_mode = WAL")
db.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT,
  archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER,
  status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT,
  ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_thread_item_counts (thread_id TEXT PRIMARY KEY, item_count INTEGER);
""")
SEQ = [0]
LAUNCH = "mcp:launch:abc"
NUDGE = "message:mcp:client%3Aaa:thread-send:bb"
WATCH = "message:pr-watch:cc"


def thread(tid, ticket, count, pull=None, settled=False, archived=False):
    body = {"pullRequests": pull or [], "settledAt": "2026-12-01T00:00:00Z" if settled else None}
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?)",
               (tid, "p", f"{kp}-{ticket} worker" if ticket else "no ticket", "2026-12-01" if archived else None, None, json.dumps(body)))
    db.execute("INSERT INTO orchestration_v2_projection_thread_item_counts VALUES (?,?)", (tid, count))


def run(tid, ordinal, status, message):
    rid = f"run:thread:{quote(tid, safe='')}:ordinal:{ordinal}"
    db.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
               (rid, tid, ordinal, status, json.dumps({"userMessageId": message})))
    return rid


def error(tid, rid, failure):
    SEQ[0] += 1
    db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?)",
               (f"i{SEQ[0]}", tid, rid, SEQ[0], "error", "failed", f"2026-12-02T00:00:{SEQ[0]:02d}Z",
                json.dumps({"failure": failure})))


def command(tid, rid, text, code):
    SEQ[0] += 1
    db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?)",
               (f"i{SEQ[0]}", tid, rid, SEQ[0], "command_execution", "completed", "2026-12-02",
                json.dumps({"input": text, "exitCode": code})))


PROSE = "You have hit your usage limit. Visit https://example.test/billing to buy credits"
thread("tq", 901, 40)
error("tq", run("tq", 1, "completed", LAUNCH), {"class": "provider_error", "code": "stale", "message": "old"})
error("tq", run("tq", 2, "failed", NUDGE), {"class": "usage_limit", "code": "usageLimitExceeded",
                                            "resetAt": "2026-12-09T05:01:33.000Z", "message": PROSE})
thread("tn", 902, 40)
error("tn", run("tn", 1, "error", LAUNCH), {"class": "transport_error", "code": "responseStreamDisconnected",
                                           "resetAt": "2026-12-09T05:01:33.000Z", "message": PROSE})
thread("ts", 903, 40)
error("ts", run("ts", 1, "failed", LAUNCH), {"class": "provider_error", "code": "cyberPolicy", "message": PROSE})
thread("tu", 904, 40)
error("tu", run("tu", 1, "failed", LAUNCH), {"class": "usage_limit", "code": "bad code", "message": PROSE})
thread("tz", 905, 3)
run("tz", 1, "failed", LAUNCH)
thread("td", 906, 3)
run("td", 1, "completed", LAUNCH)
thread("te", 907, 6)
run("te", 1, "completed", "message:delegated-task:xx")
thread("tr", 908, 2)
run("tr", 1, "completed", LAUNCH)
run("tr", 2, "completed", NUDGE)
thread("to", 909, 2)
run("to", 1, "completed", LAUNCH)
run("to", 2, "completed", "0a1b2c3d-1111-4222-8333-444455556666")
thread("th", 910, 40)
run("th", 1, "completed", LAUNCH)
thread("tp", 911, 3, pull=[{"number": 1}])
run("tp", 1, "completed", LAUNCH)
thread("tm", 912, 3)
mrid = run("tm", 1, "completed", LAUNCH)
command("tm", mrid, "git add a && git commit -q -m x", "0")
thread("tf", 913, 3)
frid = run("tf", 1, "completed", LAUNCH)
command("tf", frid, "git commit -q -m x", "1")
thread("ty", 923, 3)
yrid = run("ty", 1, "completed", LAUNCH)
command("ty", yrid, "git -C /work commit -q -m x", "0")
thread("tj", 924, 3)
jrid = run("tj", 1, "completed", LAUNCH)
command("tj", jrid, "git --git-dir /w/.git commit -q -m x", "0")
thread("tq2", 925, 3)
qrid = run("tq2", 1, "completed", LAUNCH)
command("tq2", qrid, 'git -C "/path with spaces" commit -q -m x', "0")
thread("t1", 926, 3)
command("t1", run("t1", 1, "completed", LAUNCH), 'git --git-dir "/p with commit/.git" commit -q -m x', "0")
thread("t5", 930, 3)
command("t5", run("t5", 1, "completed", LAUNCH), "/usr/bin/bash -lc 'cd /w && git add a && git commit -q -m x'", "0")
thread("t6", 931, 3)
command("t6", run("t6", 1, "completed", LAUNCH), "git -C /work#1 commit -m x", "0")
thread("t7", 932, 3)
command("t7", run("t7", 1, "completed", LAUNCH), "GIT_AUTHOR_NAME=x git add a\ngit commit -m x", "0")
thread("t9", 934, 3)
command("t9", run("t9", 1, "completed", LAUNCH), 'git -C "/work/a&b" commit -m x', "0")
thread("ta2", 935, 3)
command("ta2", run("ta2", 1, "completed", LAUNCH), 'git -c user.name="a\\"b;c" commit -m x', "0")
thread("tb2", 936, 3)
command("tb2", run("tb2", 1, "completed", LAUNCH), "git -c user.name='a;b' commit -m x", "0")
thread("tc2", 937, 3)
command("tc2", run("tc2", 1, "completed", LAUNCH), "git -C /work/a\\&b commit -m x", "0")
thread("tv", 922, 3)
command("tv", run("tv", 1, "completed", LAUNCH), "git log --grep=commit", "0")
thread("t8", 933, 3)
command("t8", run("t8", 1, "completed", LAUNCH), "(git add a); env git commit -m x", "0")
thread("tg", 914, 7)
run("tg", 1, "completed", LAUNCH)
thread("tb", 915, 3)
run("tb", 1, "running", LAUNCH)
thread("tx", 916, 3, settled=True)
error("tx", run("tx", 1, "failed", LAUNCH), {"class": "usage_limit", "code": "x"})
thread("ta", 917, 3, archived=True)
run("ta", 1, "completed", LAUNCH)
thread("tk", None, 3)
run("tk", 1, "completed", LAUNCH)
thread("tw", 918, 40)
error("tw", run("tw", 1, "failed", LAUNCH), {"class": "provider_error", "code": "api_error_529"})
thread("tt", 919, 3)
run("tt", 1, "completed", LAUNCH)
thread("outside", 920, 3)
error("outside", run("outside", 1, "failed", LAUNCH), {"class": "usage_limit", "code": "x"})
run("outside", 2, "completed", WATCH)
db.commit()
db.close()
PY

cat > "$T/holder.py" <<'PY'
import json
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA wal_autocheckpoint = 0")
db.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('tl', 'p', ?, NULL, NULL, ?)",
           (sys.argv[3] + "-921 worker", json.dumps({"pullRequests": []})))
db.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('run:tl:1', 'tl', 1, 'failed', '{}')")
db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES ('il', 'tl', 'run:tl:1', 1, 'error', 'failed', '2026-12-03', ?)",
           (json.dumps({"failure": {"class": "provider_error", "code": "api_error_500"}}),))
db.commit()
open(sys.argv[2], "w").close()
time.sleep(60)
PY

PROJ="$T/proj"
mkdir -p "$PROJ"
DOC="$PROJ/chief.md"
printf '# chief\n' > "$DOC"
printf '{"schema":1,"workers":[{"t3_thread":"tq"},{"t3_thread":"tn"},{"t3_thread":"ts"},{"t3_thread":"tu"},{"t3_thread":"tz"},{"t3_thread":"td"},{"t3_thread":"te"},{"t3_thread":"tr"},{"t3_thread":"to"},{"t3_thread":"th"},{"t3_thread":"tp"},{"t3_thread":"tm"},{"t3_thread":"tf"},{"t3_thread":"t5"},{"t3_thread":"t9"},{"t3_thread":"ta2"},{"t3_thread":"tb2"},{"t3_thread":"tc2"},{"t3_thread":"tv"},{"t3_thread":"t8"},{"t3_thread":"t6"},{"t3_thread":"t7"},{"t3_thread":"t1"},{"t3_thread":"tj"},{"t3_thread":"tq2"},{"t3_thread":"ty"},{"t3_thread":"tg"},{"t3_thread":"tb"},{"t3_thread":"tx"},{"t3_thread":"ta"},{"t3_thread":"tk"},{"t3_thread":"tt"},{"t3_thread":"tl"},{"t3_thread":"pending"}]}\n' > "$PROJ/chief.fleet.json"
DB="$T/state/statev2.sqlite"
mkdir -p "$T/state"
python3 -I "$T/build.py" "$DB" "$KP" || { echo "FAIL: fixture database was not built"; exit 1; }
export T3_CTX_DB="$DB"

out="$(bash "$ROWS" --doc "$DOC" 2>"$T/err")"; rc=$?
check "the helper exits 0 on the fixture database" "0" "$rc"
want="$({
    row 901 tq r2 usage_limit usageLimitExceeded 2026-12-09T05:01:33.000Z
    row 902 tn r1 transport_error responseStreamDisconnected -
    row 903 ts r1 safety_refusal cyberPolicy -
    row 904 tu r1 usage_limit - -
    row 905 tz r1 unknown - -
    row 906 td r1 early_exit 3 -
    row 907 te r1 early_exit 6 -
    row 913 tf r1 early_exit 3 -
    row 919 tt r1 early_exit 3 -
} | sort)"
check "failed runs and dead launch completions are the only rows" "$want" "$(printf '%s\n' "$out" | sort)"
check "a quota failure carries its reset time" "1" "$(printf '%s\n' "$out" | grep -c "^$KP-901	tq	r2	usage_limit	usageLimitExceeded	2026-12-09T05:01:33.000Z$")"
check "a non-quota failure has no reset time even when the record carries one" "-" "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "tn" { print $6 }')"
check "a provider safety refusal is class safety_refusal" "safety_refusal" "$(printf '%s\n' "$out" | awk -F'\t' '$2 == "ts" { print $4 }')"
check "a nudge reply is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tr	')"
check "an operator reply is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	to	')"
check "a healthy long run is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	th	')"
check "a run with a pull request is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tp	')"
check "a run with a commit is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tm	')"
check "a commit through git -C is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	ty	')"
check "a commit inside bash -lc is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t5	')"
check "a commit with a # in an argument is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t6	')"
check "a commit through a quoted path holding a separator is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t9	')"
check "a commit with an escaped quote and a separator in a quoted value is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	ta2	')"
check "a commit with a separator in a single-quoted value is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tb2	')"
check "a commit with a backslash-escaped separator is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tc2	')"
check "a command that only mentions commit counts as a commit, so a missed early exit is the only error" "0" "$(printf '%s\n' "$out" | grep -c '	tv	')"
check "a commit after a subshell and env is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t8	')"
check "a commit after an env assignment on a new line is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t7	')"
check "a commit through a quoted --git-dir path is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	t1	')"
check "a commit through --git-dir is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tj	')"
check "a commit through a quoted git -C path is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tq2	')"
check "a run over six items is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tg	')"
check "a running thread is not flagged" "0" "$(printf '%s\n' "$out" | grep -c '	tb	')"
check "a settled thread is not reported" "0" "$(printf '%s\n' "$out" | grep -c '	tx	')"
check "an archived thread is not reported" "0" "$(printf '%s\n' "$out" | grep -c '	ta	')"
check "a thread outside the manifest is not reported" "0" "$(printf '%s\n' "$out" | grep -c 'outside')"
check "no prose or message text reaches the output" "0" "$(printf '%s\n' "$out" | grep -c -e 'usage limit' -e 'billing' -e 'bad code')"
check "stderr stays empty" "" "$(cat "$T/err")"

bad=0
while IFS="$(printf '\t')" read -r tk id run cls code reset extra; do
    [ -n "$tk" ] || continue
    ok=1
    [[ "$tk" =~ ^[A-Z][A-Z0-9_]*-[0-9]+$ ]] || ok=0
    for v in "$id" "$run" "$cls" "$code"; do
        case "$v" in ''|*[!A-Za-z0-9:._-]*) ok=0 ;; esac
        [ "${#v}" -le 80 ] || ok=0
    done
    [[ "$reset" =~ ^(-|[0-9][0-9TZ:.+-]*)$ ]] || ok=0
    [ -z "$extra" ] || ok=0
    [ "$ok" -eq 1 ] || bad=$((bad+1))
done <<EOF
$out
EOF
check "every row passes the strict six-column token check of the waiter" "0" "$bad"

check "the database directory holds no sidecar after a run" "statev2.sqlite" "$(listing)"

bash "$ROWS" --doc "$DOC" >/dev/null 2>&1; rc1=$?
bash "$ROWS" --doc "$DOC" >/dev/null 2>&1; rc2=$?
check "a repeated run is stable and still leaves no sidecar" "0|0|statev2.sqlite" "$rc1|$rc2|$(listing)"

python3 -I "$T/holder.py" "$DB" "$T/ready" "$KP" &
HOLDER=$!
n=0
while [ ! -f "$T/ready" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n+1)); done
before="$(listing)"
wal_out="$(bash "$ROWS" --doc "$DOC" 2>/dev/null)"; rc=$?
after="$(listing)"
check "a database with a pending WAL is read with its uncommitted-to-main rows" "1" "$(printf '%s\n' "$wal_out" | grep -c "^$KP-921	tl	r1	provider_error	api_error_500	-$")"
check "a pending-WAL read exits 0" "0" "$rc"
check "a pending-WAL read creates and removes no file" "$before" "$after"
kill "$HOLDER" 2>/dev/null
wait "$HOLDER" 2>/dev/null
HOLDER=""

none="$(T3_CTX_DB="$T/absent.sqlite" bash "$ROWS" --doc "$DOC" 2>/dev/null)"; rc=$?
check "a missing database prints nothing and exits non-zero" "|3" "$none|$rc"
printf 'not a database, just text\n' > "$T/garbage.sqlite"
bad_out="$(T3_CTX_DB="$T/garbage.sqlite" bash "$ROWS" --doc "$DOC" 2>/dev/null)"; rc=$?
check "an unreadable database prints nothing and exits non-zero" "|3" "$bad_out|$rc"
check "an unreadable database directory gains no sidecar" "absent-not-created" "$([ -e "$T/garbage.sqlite-wal" ] || [ -e "$T/garbage.sqlite-shm" ] || echo absent-not-created)"

mkdir -p "$T/empty"
printf '# chief\n' > "$T/empty/chief.md"
none="$(bash "$ROWS" --doc "$T/empty/chief.md" 2>/dev/null)"; rc=$?
check "a chief with no fleet manifest prints nothing and exits 0" "|0" "$none|$rc"
printf 'not json\n' > "$T/empty/chief.fleet.json"
none="$(bash "$ROWS" --doc "$T/empty/chief.md" 2>/dev/null)"; rc=$?
check "an unreadable fleet manifest prints nothing and exits 2" "|2" "$none|$rc"
printf '{"workers":{}}\n' > "$T/empty/chief.fleet.json"
none="$(bash "$ROWS" --doc "$T/empty/chief.md" 2>/dev/null)"; rc=$?
check "a manifest whose workers is not an array prints nothing and exits 2" "|2" "$none|$rc"
printf '{"workers":5}\n' > "$T/empty/chief.fleet.json"
none="$(bash "$ROWS" --doc "$T/empty/chief.md" 2>/dev/null)"; rc=$?
check "a numeric workers value prints nothing and exits 2" "|2" "$none|$rc"
none="$(bash "$ROWS" --doc "$T/empty/absent.md" 2>/dev/null)"; rc=$?
check "a missing chief document exits 2" "|2" "$none|$rc"
none="$(bash "$ROWS" 2>/dev/null)"; rc=$?
check "no --doc exits 2" "|2" "$none|$rc"

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failure(s)"
[ "$fails" -eq 0 ]
