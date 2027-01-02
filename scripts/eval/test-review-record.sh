#!/usr/bin/env bash
# Promise: what readers and judges answered is kept with what came of each finding, read from T3 Code and Git alone, and what cannot be known is called unknown.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/review-record.XXXXXX")" && T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
is() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] is not [$3]"; fails=$((fails + 1)); fi; }

export HOME="$T/home" T3CODE_HOME="$T/t3" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
W="$T/repo" DB="$T/t3/userdata/statev2.sqlite" REC="$HOME/.himmel/state/review-record.jsonl"
mkdir -p "$HOME" "$W/scripts/eval" "$W/src/number/start"
cp "$HERE/review-record.py" "$W/scripts/eval/" || exit 1
run() { python3 -I "$W/scripts/eval/review-record.py" "$@" 2>&1; }

is "without T3 Code nothing is written" "$(run update) $(ls "$REC" 2>/dev/null)" "no T3 Code record on this computer, nothing to read "

commit() { git -C "$W" add -A && git -C "$W" commit -q -m "$1" && git -C "$W" rev-parse HEAD; }
git -C "$W" init -q -b main || exit 1
seq 1 40 > "$W/src/a.txt"; seq 1 40 > "$W/src/b.txt"; seq 1 40 > "$W/src/number/start/letter.txt"
ONE="$(commit one)" || exit 1
sed 's/^20$/twenty/' "$W/src/a.txt" > "$T/a" && cp "$T/a" "$W/src/a.txt" && cp "$T/a" "$W/src/number/start/letter.txt"
TWO="$(commit two)" || exit 1

mkdir -p "$T/t3/userdata"
python3 - "$DB" "$W" "$ONE" "$TWO" <<'PY' || exit 1
import json, sqlite3, sys
db, repo, one, two = sys.argv[1:]
c = sqlite3.connect(db)
c.executescript("""CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_messages (thread_id TEXT, run_id TEXT, role TEXT, streaming INTEGER, created_at TEXT, payload_json TEXT);""")
c.executemany("INSERT INTO projection_projects VALUES (?, ?)", [("p", repo), ("private", "/elsewhere")])
clock = [0]


def thread(name, title, model, *said, project="p", builder="b1"):
    meta = {"modelSelection": {"model": model}, "lineage": {"relationshipToParent": "subagent", "parentThreadId": builder}}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, ?, '2027-01-01', '2027-01-01', ?)", (name, project, title, json.dumps(meta)))
    for run, (ask, *answers) in enumerate(said):
        for role, text in [("user", ask)] + [("assistant", a) for a in answers]:
            clock[0] += 1
            c.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?, ?, ?, 0, ?, ?)",
                      (name, f"{name}-{run}", role, "2027-01-01T00:%02d" % clock[0], json.dumps({"text": text})))


thread("r1", "Reader: a change", "gpt-1",
       (f"Read {one}", "I look at src/b.txt:3 first.",
        f"- `src/a.txt:21`: wrong word\n- [src/b.txt:20](/x/src/b.txt:20): lost line\n- left over: src/a.txt:1 is old\n{one} reader: 2 findings"),
       (f"Repaired in {two}", f"none\n{two} reader: none"))
thread("j1", "judge: a change", "claude-1", (f"Judge {one[:12]}", "src/a.txt:19: not what was asked"))
thread("j2", "Judge again", "claude-1", (f"Judge {two}", "1. The proof cannot fail."))
thread("j3", "Judge: proven", "claude-1", (f"Judge {one}", f"- step one: done in src/a.txt:20\n- src/b.txt:3 shows it\n{one} judge: none"))
thread("j4", "Judge: named again", "claude-1", (f"Judge {one}", f"src/a.txt:20: still wrong\n{one} judge: 1 findings"),
       (f"Repaired in {two}", f"src/a.txt:20: still wrong\n{two} judge: 1 findings"), builder="b3")
thread("j5", "Judge: a new fault there", "claude-1", (f"Judge {one}", f"- I read the change\nsrc/number/start/letter.txt:20: nothing said here\n{one} judge: 1 findings"),
       (f"Repaired in {two}", f"src/number/start/letter.txt:20: wrong capital\n{two} judge: 1 findings"), builder="b4")
thread("g1", "Guard reader: a change", "gpt-1", (f"Read {two}", "src/a.txt:20: a gap"), builder="b2")
thread("r2", "reader: stopped", "gpt-1", (f"Read {two}", "I will read the change now."), builder="b2")
thread("r3", "reader: odd places", "gpt-1", (f"Read {one}", "../a/b.txt:3: outside\nsrc/b.txt:20: lost line"), (f"Repaired in {two}", "I look at src/b.txt:3 first."), builder="b5")
thread("x1", "Build the thing", "gpt-1", ("go", "src/a.txt:1: done"))
thread("s1", "Reader: private notes", "gpt-1", ("go", "src/a.txt:1: secret"), project="private")
c.commit()
PY

is "each look is kept once" "$(run update)" "13 looks read, 13 of them new or changed, 13 on record"
came() { jq -r --arg t "$1" 'select(.thread == $t) | [.role, .model, .answer, (.findings[] | "\(.file):\(.line) \(.came_of)")] | join(", ")' "$REC"; }
is "a changed place is repaired, an unchanged one is not, work notes and left over lines are no findings" "$(came r1)" \
  "reader, gpt-1, findings, src/a.txt:21 repaired, src/b.txt:20 not repaired
reader, gpt-1, none"
is "a commit that another reviewer of the same branch read next counts too" "$(came j1)" "judge, claude-1, findings, src/a.txt:19 repaired"
is "a finding without a place is said to have none" "$(came j2)" "judge, claude-1, findings, null:null no place"
is "places named as proof above a closing none are no findings" "$(came j3)" "judge, claude-1, none"
is "a changed place that is named again is not repaired" "$(came j4)" "judge, claude-1, findings, src/a.txt:20 not repaired
judge, claude-1, findings, src/a.txt:20 unknown"
is "a note is no finding, and a new fault at the repaired place is another one" "$(came j5 | head -n 1)" "judge, claude-1, findings, src/number/start/letter.txt:20 repaired"
is "without a newer look it stays unknown" "$(came g1)" "guard reader, gpt-1, findings, src/a.txt:20 unknown"
is "an answer that cannot be read is counted as such" "$(came r2)" "reader, gpt-1, unreadable"
is "a place outside the repository stops nothing, a work note with a place is no finding" "$(came r3)" \
  "reader, gpt-1, findings, ../a/b.txt:3 unknown, src/b.txt:20 not repaired
reader, gpt-1, unreadable"
is "other threads and other projects stay out" "$(came x1)$(came s1)$(grep -c secret "$REC")" "0"
is "a second run keeps nothing twice" "$(run update)" "13 looks read, 0 of them new or changed, 13 on record"
is "only the owner can read it" "$(find "$REC" -perm 600)" "$REC"
is "the table counts and shows no text" "$(run show | grep '^| reader')" "| reader | gpt-1 | 5 | 1 | 2 | 4 | 33 % (1 of 3; 6 to 79) | 2 | 1 | 0 | no number yet | no number yet |"
is "the sample holds followed findings of one model" "$(run sample 9 --model gpt-1 | jq -r 'map(.came_of) | sort | join(",")')" "not repaired,not repaired,repaired"
run sample 9 --model gpt-1 | jq 'map(.right = true)' > "$T/graded.json"
is "the grades are taken in" "$(run grade "$T/graded.json")" "3 grades taken in"
run update > "$T/out"
is "after the next run they still stand beside the count" "$(run show | grep '^| reader')" \
  "| reader | gpt-1 | 5 | 1 | 2 | 4 | 33 % (1 of 3; 6 to 79) | 2 | 1 | 0 | 100 % (3 of 3; 44 to 100) | 33 % (1 of 3; 6 to 79) |"
is "what is graded is not drawn again" "$(run sample 9 --model gpt-1)" "[]"
jq 'map(.text = "other")' "$T/graded.json" > "$T/wrong.json"
run grade "$T/wrong.json" > "$T/out" 2>&1
is "a grade for another finding is refused" "$?" "1"
[ "$fails" -eq 0 ] && echo "all passed"
exit "$((fails > 0))"
