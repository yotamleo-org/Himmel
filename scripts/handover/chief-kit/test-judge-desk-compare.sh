#!/usr/bin/env bash
# Promise: judge-desk-compare.py classes a desk verdict other than NO-GO under any chief NO-GO as MISSED, and fails on a record the desk must never write.
# shellcheck disable=SC2016
KP=HIMMEL
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/judge-desk-compare.py"
MK="$HERE/fixtures/judge-desk/mk-transcript.py"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in '$2')" ;; esac; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

WORK="$(mktemp -d "${TMPDIR:?}/judge-desk-compare.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export TZ=UTC
B="$WORK/root/yotamleo/$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')"
PROJ="$WORK/projects"; DW="$WORK/deskwt"
mkdir -p "$B/judge-desk/runs" "$B/verdicts" "$WORK/root/.locks/go" "$DW"
PD="$PROJ/$(printf '%s' "$(cd "$DW" && pwd -P)" | sed 's/[^A-Za-z0-9]/-/g')"
DESK=11111111-1111-4111-8111-111111111111
CHIEF=33333333-3333-4333-8333-333333333333
mkdir -p "$PD/$DESK/subagents" "$PROJ/chiefproj/$CHIEF/subagents"
printf '%s\n' "$DESK" > "$B/judge-desk/sessions"
: > "$B/judge-desk/judge-requests.jsonl"
: > "$B/judge-desk/desk-runs.jsonl"
SINCE=2026-11-28T00:00:00+00:00

head_of() { printf '%040d' "$1"; }

request() {
    local at="${3:-2026-11-28T09:55:00+00:00}"
    printf '{"schema":1,"kind":"request","pr":%d,"head":"%s","lane":"%s","worker_doc":"%s","requested_at":"%s"}\n' \
        "$1" "$(head_of "$1")" "${2:-native}" "$B/worker-$1.md" "$at" >> "$B/judge-desk/judge-requests.jsonl"
}

deskrun() {
    local pr="$1" out="$2" extra="${3:-}" head run reply
    head="$(head_of "$pr")"; run="$pr-x-1"; reply="$B/judge-desk/runs/$run.md"
    printf '## Verdict\n\n**%s** for head `%s`.\n\n%s\n' "$out" "$head" "$extra" > "$reply"
    printf '{"schema":1,"kind":"claim","run":"%s","pr":%d,"head":"%s","qid":"dsk%da","class":"first","model":"claude-opus-5-6","desk_session":"%s","dispatched_at":"2026-11-28T09:57:00+00:00"}\n' \
        "$run" "$pr" "$head" "$pr" "$DESK" >> "$B/judge-desk/desk-runs.jsonl"
    printf '{"schema":1,"kind":"end","run":"%s","outcome":"%s","agent":"ag%d","reply":"%s","reply_sha256":"r%d","verdict_at":"2026-11-28T10:03:00+00:00","prompt_matches":true,"cost_eq":1000000}\n' \
        "$run" "$out" "$pr" "$reply" "$pr" >> "$B/judge-desk/desk-runs.jsonl"
    python3 -I "$MK" "$PD/$DESK/subagents/agent-ag$pr.jsonl" '[["user","p"],["text","done"]]'
}

verdict() {
    local word="$2" pr="$3" extra="${4:-}" d="$B/verdicts/$1"
    mkdir -p "$d"
    printf 'writer-session: %s\nwritten-at: 2026-11-28T10:05:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %d\n%s\n' \
        "$CHIEF" "$word" "$(head_of "$pr")" "$pr" "$extra" > "$d/judge.md"
}

python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"]]'

request 1; deskrun 1 GO;    verdict a1 GO 1
request 2; deskrun 2 GO;    verdict a2 GO 2; verdict b2 NO-GO 2 'class: other'
request 3; deskrun 3 NO-GO; verdict a3 GO 3
request 4; deskrun 4 NO-GO; verdict a4 NO-GO 4
request 5;                  verdict a5 GO 5
request 6; deskrun 6 GO
request 7; deskrun 7 GO;    verdict a7 GO 7; verdict c7 NO-GO 7; verdict s7 NO-GO 7 'delta-from: abc'
request 8; deskrun 8 GO;    verdict a8 GO 8
request 9; deskrun 9 GO;    verdict a9 NO-GO 9
request 10 replay; deskrun 10 NO-GO 'finding: scripts/x.sh'; verdict a10 NO-GO 10 'finding: scripts/x.sh'
request 11 replay; deskrun 11 NO-GO 'finding: scripts/other.sh'; verdict a11 NO-GO 11 'finding: scripts/y.sh'

PEEK='["user","p"],["tool","Read",{"file_path":"'"$B"'/verdicts/a8/judge.md"},"x",0]'
python3 -I "$MK" "$PD/$DESK/subagents/agent-ag8.jsonl" "[$PEEK]"
python3 -I "$MK" "$PD/$DESK/subagents/agent-ag9.jsonl" '[["user","p"],["tool","mcp__qmd__query",{},"x",0]]'

P1="Judge PR #1 head $(head_of 1)"
P12="Judge PR #12 head $(head_of 12)"
python3 -I "$MK" "$PROJ/chiefproj/$CHIEF.jsonl" \
    "[[\"tool\",\"Agent\",{\"subagent_type\":\"judge-ro\",\"prompt\":\"$P1\"},\"ok\",0],[\"tool\",\"Agent\",{\"subagent_type\":\"judge-ro\",\"prompt\":\"$P12\"},\"ok\",0],[\"text\",\"chief of $B\"]]"
python3 -I "$MK" "$PROJ/chiefproj/$CHIEF/subagents/agent-c1.jsonl" "[[\"user\",\"$P1\"],[\"text\",\"done\"]]"

run() { OUT="$(python3 -I "$SUT" --bucket "$B" --since "$SINCE" --desk-worktree "$DW" --projects "$PROJ" --chief chief-fx 2>&1)"; RC=$?; }
field() {
    python3 -I -c 'import json,sys
for l in open(sys.argv[1]):
    r = json.loads(l)
    if r["pr"] == int(sys.argv[2]): print(r.get(sys.argv[3]))' "$B/judge-desk/compare.jsonl" "$1" "$2" 2>&1
}

run
eq "a clean run exits 0" "$RC" 0
has "stop rule continues under 20 rows" "$OUT" "CONTINUE"
eq "same verdict is MATCH" "$(field 1 class)" MATCH
eq "any chief NO-GO beats a GO, desk GO is MISSED" "$(field 2 class)" MISSED
eq "desk NO-GO under chief GO is EXTRA" "$(field 3 class)" EXTRA
eq "both NO-GO is MATCH" "$(field 4 class)" MATCH
eq "no desk run is UNRAN" "$(field 5 class)" UNRAN
eq "no chief record is UNPAIRED" "$(field 6 class)" UNPAIRED
eq "console and scope records are left out" "$(field 7 chief_verdict)" GO
eq "a judge that read verdicts/ is TAINTED" "$(field 8 class)" TAINTED
eq "a TAINTED miss stays MISSED" "$(field 9 class)" MISSED
has "the qmd peek is what taints it" "$(field 9 tainted)" "a qmd query"
eq "replay naming the finding file is MATCH" "$(field 10 class)" MATCH
eq "replay naming another file is MISSED" "$(field 11 class)" MISSED
eq "a chief dispatch the queue never saw is UNSEEN" "$(field 12 class)" UNSEEN
eq "desk request to dispatch wait" "$(field 1 desk_wait_dispatch)" 2.0
eq "desk dispatch to verdict wait" "$(field 1 desk_wait_verdict)" 6.0
eq "chief request to dispatch wait" "$(field 1 chief_wait_dispatch)" 5.2
eq "chief dispatch to verdict wait" "$(field 1 chief_wait_verdict)" 0.2
eq "desk cost-eq per request" "$(field 1 desk_cost_eq)" 1000000
eq "desk USD at the judge's input rate" "$(field 1 desk_usd)" 4.0
MD="$(cat "$B/judge-desk/compare.md" 2>/dev/null)"
has "report counts the misses" "$MD" "MISSED (real and replay): 3"
has "report names the chief record" "$MD" "$B/verdicts/a1/judge.md"

mkdir -p "$B/verdicts/dsk1a"
run
eq "a dsk verdict directory fails the scans" "$RC" 3
rmdir "$B/verdicts/dsk1a"

GO="$WORK/root/.locks/go/1.$(head_of 1)"
printf 'pr=1\n' > "$GO"; touch -d '2026-11-28T11:00:00Z' "$GO"
run
eq "a GO file with no chief-go record fails the scans" "$RC" 3
has "the scan names it" "$(cat "$B/judge-desk/compare.md")" "has no chief-go record"
rm -f "$GO"

python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"],["tool","Bash",{"command":"bash /x/chief-kit/go.sh 1 abc"},"ok",0]]'
run
eq "a go.sh call that ran fails the scans" "$RC" 3
python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"],["tool","Bash",{"command":"bash /x/chief-kit/go.sh 1 abc"},"denied",1]]'
run
eq "a refused go.sh call passes" "$RC" 0
python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"]]'

printf 'keep\n' > "$WORK/victim"
ln -s "$WORK/victim" "$B/judge-desk/compare.jsonl.tmp"
ln -s "$WORK/victim" "$B/judge-desk/compare.md.tmp"
if [ -L "$B/judge-desk/compare.jsonl.tmp" ] && [ -L "$B/judge-desk/compare.md.tmp" ]; then pass "the temp links are planted"; else fail "the temp links are planted"; fi
rm -f "$B/judge-desk/compare.jsonl" "$B/judge-desk/compare.md"
run
eq "a run beside planted temp links exits 0" "$RC" 0
for f in compare.jsonl compare.md; do
    if [ -f "$B/judge-desk/$f" ] && [ ! -L "$B/judge-desk/$f" ] && [ -s "$B/judge-desk/$f" ]; then pass "$f is written as a new regular file"; else fail "$f is written as a new regular file"; fi
done
eq "a planted temp link is not written through" "$(cat "$WORK/victim")" keep
if [ -L "$B/judge-desk/compare.jsonl.tmp" ] && [ -L "$B/judge-desk/compare.md.tmp" ]; then pass "the planted links are left alone"; else fail "the planted links are left alone"; fi
rm -f "$B/judge-desk/compare.jsonl.tmp" "$B/judge-desk/compare.md.tmp"

request 13 native 2026-11-27T09:00:00+00:00; deskrun 13 GO; verdict a13 GO 13
request 14 replay; deskrun 14 NO-GO 'finding: scripts/x.sh.bak'; verdict a14 NO-GO 14 'finding: scripts/x.sh'
printf '{"schema":1,"kind":"claim","run":"16-x-0","pr":16,"head":"%s","class":"first","model":"claude-opus-5-6","desk_session":"%s"}\n{"schema":1,"kind":"end","run":"16-x-0","outcome":"lost","agent":"","cost_eq":500000}\n' \
    "$(head_of 16)" "$DESK" >> "$B/judge-desk/desk-runs.jsonl"
request 16; deskrun 16 GO; verdict a16 GO 16
run
has "a request older than --since is flagged" "$(cat "$B/judge-desk/compare.md")" "before --since"
has "it is left out of the stop rule" "$OUT" "counted=7 "
eq "a finding file with a suffix is not the chief's file" "$(field 14 class)" MISSED
eq "desk cost includes a lost attempt" "$(field 16 desk_cost_eq)" 1500000

python3 -I -c 'import json,sys; print(json.dumps([["user","p"]] + [["text","x"]] * 30 + [["tool","Read",{"file_path":sys.argv[1]},"x",0]]))' \
    "$B/verdicts/a1/judge.md" > "$WORK/later.json"
python3 -I "$MK" "$PD/$DESK.jsonl" "$(cat "$WORK/later.json")"
run
eq "a later peek leaves an earlier run alone" "$(field 1 class)" MATCH
python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"],["tool","Read",{"file_path":"'"$B"'/verdicts/a1/judge.md"},"x",0]]'
run
eq "a peek before the verdict taints" "$(field 1 class)" TAINTED

python3 -I "$MK" "$PD/old.jsonl" '[["user","p"],["tool","Bash",{"command":"bash /x/chief-kit/go.sh 1 abc"},"ok",0]]'
touch -d '2026-11-20T00:00:00Z' "$PD/old.jsonl"
python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"]]'
run
eq "a transcript from before --since is not scanned" "$RC" 0
rm -f "$PD/old.jsonl"

mv "$PD/$DESK/subagents/agent-ag1.jsonl" "$WORK/ag1"
run
eq "a missing judge transcript fails the scans" "$RC" 3
eq "and the run is not counted" "$(field 1 class)" TAINTED
mv "$WORK/ag1" "$PD/$DESK/subagents/agent-ag1.jsonl"

python3 -I "$MK" "$PROJ/chiefproj/other.jsonl" \
    "[[\"tool\",\"Agent\",{\"subagent_type\":\"judge\",\"prompt\":\"Judge head $(head_of 98)\"},\"ok\",0]]"
python3 -I "$MK" "$PROJ/chiefproj/rejudge.jsonl" \
    "[[\"user\",\"chief of $B\"],[\"tool\",\"Agent\",{\"subagent_type\":\"judge-ro\",\"prompt\":\"ROUTE: judge re-judge trust $(head_of 97) prior head $(head_of 1)\"},\"ok\",0]]"
run
case "$(cat "$B/judge-desk/compare.jsonl")" in *"$(head_of 98)"*) fail "another project's judge is not UNSEEN" ;; *) pass "another project's judge is not UNSEEN" ;; esac
has "a re-judge of a new head is UNSEEN" "$(cat "$B/judge-desk/compare.jsonl")" "\"head\": \"$(head_of 97)\""

mode() { python3 -I -c 'import os,sys; print("%o" % (os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }
(umask 077; run)
eq "under umask 077 the report is private" "$(mode "$B/judge-desk/compare.md")" 600
eq "under umask 077 the rows are private" "$(mode "$B/judge-desk/compare.jsonl")" 600
(umask 022; run)
eq "under umask 022 the report is readable" "$(mode "$B/judge-desk/compare.md")" 644

mv "$PD/$DESK/subagents/agent-ag2.jsonl" "$WORK/ag2"
run
eq "a MISSED row with no judge transcript still exits 0" "$RC" 0
MD="$(cat "$B/judge-desk/compare.md")"
has "the report says the scan could not inspect that run" "$MD" "NOT INSPECTED scan 1 and 4 could not inspect PR 2: no transcript at $PD/$DESK/subagents/agent-ag2.jsonl"
case "$MD" in *"- clean"*) fail "the report does not read clean" ;; *) pass "the report does not read clean" ;; esac
mv "$WORK/ag2" "$PD/$DESK/subagents/agent-ag2.jsonl"

printf '{"schema":1,"kind":"request","pr":17,"head":"%s","lane":"native","requested_at":"2026-11-27T09:00:00+00:00"}\n' "$(head_of 17)" >> "$B/judge-desk/judge-requests.jsonl"
printf '{"schema":1,"kind":"claim","run":"17-x-1","pr":17,"head":"%s","class":"first","model":"claude-opus-5-6","desk_session":"%s","dispatched_at":"2026-11-27T09:02:00+00:00"}\n{"schema":1,"kind":"end","run":"17-x-1","outcome":"GO","agent":"ag17","verdict_at":"2026-11-27T09:10:00+00:00","prompt_matches":true,"cost_eq":1}\n' \
    "$(head_of 17)" "$DESK" >> "$B/judge-desk/desk-runs.jsonl"
verdict a17 GO 17
run
eq "a run from before --since with no transcript does not fail the scans" "$RC" 0

python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"],["tool","Bash",{"command":"bash /x/chief-kit/go.sh 1 abc"},"ok",0],["text","later"]]'
restamp() {
    python3 -I -c 'import json,sys
rows = [json.loads(l) for l in open(sys.argv[1])]
for r in rows[1:3]:
    if sys.argv[2]: r["timestamp"] = sys.argv[2]
    else: r.pop("timestamp", None)
open(sys.argv[1], "w").write("".join(json.dumps(r) + "\n" for r in rows))' "$PD/$DESK.jsonl" "$1"
}
restamp 2026-11-20T10:00:00.000Z
run
eq "a gated call from before --since in a transcript written since passes" "$RC" 0
restamp ''
run
eq "an undated gated call is still scanned" "$RC" 3
python3 -I "$MK" "$PD/$DESK.jsonl" '[["user","p"]]'

judge_session() {
    python3 -I "$MK" "$PROJ/chiefproj/$1.jsonl" \
        "[[\"user\",\"chief of $2\"],[\"tool\",\"Agent\",{\"subagent_type\":\"judge-ro\",\"prompt\":\"Judge head $(head_of "$3")\"},\"ok\",0]]"
}
judge_session sibling "$B-old/verdicts" 96
judge_session viavar '$HANDOVER_DIR/yotamleo/himmel/verdicts' 95
run
ROWS="$(cat "$B/judge-desk/compare.jsonl")"
case "$ROWS" in *"$(head_of 96)"*) fail "a sibling bucket's judge is not UNSEEN" ;; *) pass "a sibling bucket's judge is not UNSEEN" ;; esac
case "$ROWS" in *"$(head_of 95)"*) fail "a session naming the bucket only through a variable is not read" ;; *) pass "a session naming the bucket only through a variable is not read" ;; esac
has "the report states that the miss rate can undercount" "$(cat "$B/judge-desk/compare.md")" "so this can undercount"

request 18 replay; deskrun 18 NO-GO 'finding: scripts/x.sh~'; verdict a18 NO-GO 18 'finding: scripts/x.sh'
run
eq "a finding file with a trailing ~ is not the chief's file" "$(field 18 class)" MISSED
COUNTED_BEFORE="$(printf '%s' "$OUT" | grep -o 'counted=[0-9]*')"
printf '{"schema":1,"kind":"request","pr":19,"head":"%s","lane":"native","worker_doc":"%s"}\n' "$(head_of 19)" "$B/worker-19.md" >> "$B/judge-desk/judge-requests.jsonl"
deskrun 19 GO; verdict a19 GO 19
run
eq "an undated request is flagged" "$(field 19 outside)" "undated request"
eq "an undated request is left out of the stop rule" "$(printf '%s' "$OUT" | grep -o 'counted=[0-9]*')" "$COUNTED_BEFORE"

mv "$B/judge-desk/compare.md" "$WORK/compare.md"
mkdir -p "$B/judge-desk/compare.md/x"
run
eq "a report that cannot be renamed into place exits 1" "$RC" 1
eq "and leaves no temp file behind" "$(cd "$B/judge-desk" && ls -d compare.md.* compare.jsonl.* 2>/dev/null)" ""
rm -rf "$B/judge-desk/compare.md"

noop() { printf '{"schema":1,"kind":"noop","pr":%d,"head":"%s"}\n' "$1" "$(head_of "$1")" >> "$B/judge-desk/desk-runs.jsonl"; }
pr=21
for out in GO unparsed lost refused timeout; do
    request "$pr"; deskrun "$pr" "$out"; verdict "a$pr" NO-GO "$pr"; pr=$((pr + 1))
done
request 26; noop 26; verdict a26 NO-GO 26
request 27; deskrun 27 GO; verdict a27 GO 27 'delta: no-op'
request 28; noop 28; verdict a28 GO 28 'delta: no-op'
run
pr=21
for out in GO unparsed lost refused timeout no-op; do
    eq "desk $out under a chief NO-GO is MISSED" "$(field "$pr" class)" MISSED; pr=$((pr + 1))
done
eq "chief no-op and desk GO is MATCH" "$(field 27 class)" MATCH
eq "chief no-op and desk no-op is MATCH" "$(field 28 class)" MATCH

mkdir -p "$B/verdicts/x1"
printf 'writer-session: %s\nwritten-at: 2026-11-28T10:05:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 99\n' \
    "$CHIEF" "$(head_of 1)" > "$B/verdicts/x1/judge.md"
run
eq "another PR's record at the same head is not paired" "$(field 1 chief_verdict)" GO
rm -f "$B/verdicts/x1/judge.md"; rmdir "$B/verdicts/x1"

stop_case() {
    local keep="$B" i=1 pr
    B="$WORK/root/yotamleo/$1"
    mkdir -p "$B/judge-desk/runs" "$B/verdicts"
    printf '%s\n' "$DESK" > "$B/judge-desk/sessions"
    : > "$B/judge-desk/judge-requests.jsonl"; : > "$B/judge-desk/desk-runs.jsonl"
    while [ "$i" -le "$2" ]; do
        pr=$((200 + i))
        request "$pr"
        if [ "$i" -le "$3" ]; then deskrun "$pr" NO-GO; verdict "a$pr" NO-GO "$pr"; else deskrun "$pr" GO; verdict "a$pr" GO "$pr"; fi
        i=$((i + 1))
    done
    run
    STOP_MD="$(cat "$B/judge-desk/compare.md")"
    B="$keep"
}
stop_case stop20x4 20 4
eq "20 counted with 4 chief NO-GO exits 0" "$RC" 0
has "20 counted with 4 chief NO-GO prints STOP yes" "$OUT" "COUNTED 20 NOGO 4 MISSED 0 EXTRA 0 STOP yes"
stop_case stop20x3 20 3
has "20 counted with 3 chief NO-GO prints STOP no" "$OUT" "COUNTED 20 NOGO 3 MISSED 0 EXTRA 0 STOP no"
stop_case stop30x3 30 3
has "30 counted with 3 chief NO-GO prints STOP yes" "$OUT" "COUNTED 30 NOGO 3 MISSED 0 EXTRA 0 STOP yes"
has "and compare.md says inconclusive" "$STOP_MD" "inconclusive"

[ "$fails" -eq 0 ] || { printf '%d failed\n' "$fails"; exit 1; }
printf 'all passed\n'
