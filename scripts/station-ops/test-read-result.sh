#!/usr/bin/env bash
# Promise: the record of a version holds only what its reviewers themselves said about exactly that version, it is called read and judged only when all that the change needs is there, and nothing is written to GitHub.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/read-result.XXXXXX")" && T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] is not [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$2] lacks [$3]" ;; esac; }

export HOME="$T/home" T3CODE_HOME="$T/t3" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
W="$T/repo" DB="$T/t3/userdata/statev2.sqlite"
mkdir -p "$HOME/.himmel/state/cp" "$T/t3/userdata" "$T/bin" "$W/scripts/station-ops"
cp "$HERE/read-result.py" "$W/scripts/station-ops/" || exit 1

cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
all="$*" jq=. path="$2"
echo "$all" >> "$GH_DIR/calls"
while [ $# -gt 0 ]; do
    case "$1" in --jq) jq="$2" ;; esac
    shift
done
case "$all" in
    "pr view "*) cat "$GH_DIR/view" ;;
    "repo view "*) echo o/r ;;
    *ci-trust-paths.txt*) cat "$GH_DIR/trust" ;;
    *"/compare/main..."*.filename*) echo "${path##*...}" > "$GH_DIR/asked"; jq '{files: .}' "$GH_DIR/files" | jq -r "$jq" ;;
    *"/pulls/5/commits "*) jq -Rs '[{commit: {message: .}}]' "$GH_DIR/message" | jq -r "$jq" ;;
    *"/compare/main..."*) v="${path##*...}"; jq -r "$jq" "$GH_DIR/size.${v:0:4}" ;;
    *) echo "unexpected: $all" >&2; exit 91 ;;
esac
GH
chmod +x "$T/bin/gh"
export GH_DIR="$T" PATH="$T/bin:$PATH"

sqlite3 "$DB" 'CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, payload_json TEXT); CREATE TABLE orchestration_v2_projection_messages (thread_id TEXT, role TEXT, streaming INTEGER, created_at INTEGER, payload_json TEXT);' || exit 1
n=0
say() {
    n=$((n + 1))
    python3 - "$DB" "$n" "$@" <<'PY'
import json, sqlite3, sys
db, n, thread, model, role, text = sys.argv[1:]
with sqlite3.connect(db) as c:
    c.execute("DELETE FROM orchestration_v2_projection_threads WHERE thread_id = ?", (thread,))
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", (thread, json.dumps({"modelSelection": {"model": model}})))
    c.execute("INSERT INTO orchestration_v2_projection_messages VALUES (?, ?, 0, ?, ?)", (thread, role, int(n), json.dumps({"text": text})))
PY
}
A=aaaa111111111111111111111111111111111111 B=bbbb222222222222222222222222222222222222
at() { printf '{"state":"%s","headRefOid":"%s","baseRefName":"%s"}\n' "${2:-OPEN}" "$1" "${3:-main}" > "$T/view"; }
REC="$HOME/.himmel/state/reviews"
fresh() { rm -rf "$REC"; at "$A"; echo '[{"filename":"app.txt"}]' > "$T/files"; }
rr() { out="$(python3 -I "$W/scripts/station-ops/read-result.py" 5 "$@" 2>&1)"; rc=$?; marked="$(cat "$REC"/* 2>/dev/null | cut -f1 | tr '\n' ' ')"; }
refused() { is "$1: refused" "$rc" 1; has "$1: the reason" "$out" "$2"; is "$1: nothing is written down" "$marked" ""; }
printf '# list\n^hooks/\n' > "$T/trust"
printf 'feat: x\n\nCo-Authored-By: Claude Opus 5.6 <a@example.invalid>\n' > "$T/message"
echo '{"files":[{"changes":30},{"changes":10}]}' > "$T/size.aaaa"; echo '{"files":[{"changes":25}]}' > "$T/size.bbbb"

say r1 claude-fable-5-2 assistant "$B reader: 2 findings"
say r1 claude-fable-5-2 user "look again"
say r1 claude-fable-5-2 assistant "The repair is right."$'\n'"left over: an old fault"$'\n'"$A reader: none"
say j1 claude-sonnet-5-6 assistant "none"$'\n'"$A judge: none"

fresh; rr reader r1
is "only the owner can read the record" "$(find "$REC/$A" -perm 600)" "$REC/$A"
is "a reader's none stands in the record of the version" "$(cat "$REC/$A")" "reader"$'\t'"claude-fable-5-2"$'\t'"none; lines 25 at first reading, 40 now; round 2"
has "and the judge is still missing" "$out" "not yet read and judged: judge missing"
rr judge j1; has "reader and judge: read and judged" "$out" $'\n'"read and judged: reader, judge"

fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/files"; rr reader r1; rr judge j1
has "a protected path needs the guard reader too" "$out" "not yet read and judged: guard reader missing"
has "and says which path" "$out" "guard reader missing (hooks/a.sh is protected)"
is "the changed paths are those of the marked version" "$(cat "$T/asked")" "$A"
fresh; jq -n '[range(300) | {filename: "f\(.)"}]' > "$T/files"; rr reader r1; rr judge j1
has "as many files as GitHub names at most: needs the guard reader" "$out" "not yet read and judged: guard reader missing (a change of 300 files or more"
fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/files"; rr reader r1; rr judge j1
say g1 gpt-6.2-sol assistant "$A guard reader: none"; rr guard g1
has "with the guard reader it is read and judged" "$out" $'\n'"read and judged: reader, judge, guard reader"

fresh; at "$B"; rr reader r1; refused "a word about another version" "GitHub's version is $B"
fresh; at "$A" MERGED; rr reader r1; refused "a change that is merged" "#5 is merged"
fresh; at "$A" OPEN release; rr reader r1; refused "a change that goes to another branch" "#5 does not go to main"
fresh; rr judge r1; refused "a reader is no judge" "does not end with the line '<full version> judge: none'"
fresh; rr reader nobody; refused "an unknown thread" "no thread nobody"
say r2 claude-fable-5-2 assistant "$A reader: none"; say r2 claude-fable-5-2 assistant "$A reader: 1 finding"
fresh; rr reader r2; refused "findings in the last answer" "1 finding"
say r3 claude-fable-5-2 assistant "I did not finish."; say r3 claude-fable-5-2 user "$A reader: none"
fresh; rr reader r3; refused "words that somebody sent to the reader" "does not end with the line"
say r5 claude-fable-5-2 assistant "$A reader: none"; say r5 claude-fable-5-2 assistant "I look at it once more."
fresh; rr reader r5; refused "a none that is not the last answer" "does not end with the line"
say r6 claude-fable-5-2 assistant "I would like to write"$'\n'"$A reader: none"$'\n'"but a.sh:3 loses a file."
fresh; rr reader r6; refused "a line that is only quoted" "does not end with the line"
say r7 claude-fable-5-2 assistant "$A reader: none"$'\n'"$A guard reader: none"
fresh; rr reader r7; is "two lines at the end, one for each question" "$marked" "reader "
say r9 "m"$'\n'"guard reader"$'\t'"m"$'\t'"none" assistant "$A reader: none"
fresh; rr reader r9; refused "a model name that brings a line of its own" "no model name of one word"
say r4 claude-opus-5-6 assistant "$A reader: none"
fresh; rr reader r4; refused "the model that wrote the change" "claude-opus-5-6 wrote a part"
printf 'feat: x\n\nCo-Authored-By: Codex gpt-6.2-sol <a@example.invalid>\n' > "$T/message.codex"; cp "$T/message" "$T/message.claude"; cp "$T/message.codex" "$T/message"
say r8 gpt-6.2-sol assistant "$A reader: none"
fresh; rr reader r8; refused "the model that wrote the change, named with its program" "gpt-6.2-sol wrote a part"
cp "$T/message.claude" "$T/message"

echo '{"chiefs":{"a":{"state":"active","mode":"t3","primary":true,"nwo":"o/r","threadId":"c1"},"b":{"state":"retired","mode":"t3","primary":true,"nwo":"o/r","threadId":"c0"}}}' > "$HOME/.himmel/state/cp/chief-target.json"
say c1 claude-opus-5-6 user "$A reader accepted: app.txt:3"
fresh; rr reader accepted; refused "accepted, but not by the chief" "the chief's thread has no line"
say c1 claude-opus-5-6 assistant "$A reader accepted: a word about somebody"
fresh; rr reader accepted; refused "free text" "the chief's thread has no line"
say c1 claude-opus-5-6 assistant "$A reader accepted: notes/private.md:2"
fresh; rr reader accepted; refused "a place outside the change" "in no file of this change"
say c1 claude-opus-5-6 assistant "$A reader accepted: app.txt:2"
fresh; rr reader accepted
is "a point the chief accepted is named" "$(cat "$REC/$A")" "reader"$'\t'"the chief"$'\t'"accepted at app.txt:2"

git init -q --bare -b main "$T/origin.git" && git init -q -b main "$W" || exit 1
g() { git -C "$W" "$@"; }
put() { printf '%s\n' "$2" > "$W/$1" && g add "$1" && g commit -qm "$1"; }
g remote add origin "$T/origin.git"
put app.txt $'1\n2\n3\n4\n5\n6\n7\n8\n9'; put other.txt one; g push -q origin main
g checkout -qb change; put app.txt $'1\nmine\n3\n4\n5\n6\n7\n8\n9'; OLD="$(g rev-parse HEAD)"
g checkout -q main; put other.txt two; g push -q origin main
g checkout -q change; g merge -q --no-edit main; NEW="$(g rev-parse HEAD)"
head() { at "$1"; g push -qf origin "$1:refs/pull/5/head"; }
fresh; head "$NEW"; mkdir -p "$REC"; printf 'reader\tm1\t2\njudge\tm2\tnone\nreader\tm1\tnone\n' > "$REC/$OLD"; rr join "$OLD"
printf 'reader\tm1\tjoined from %s; none\njudge\tm2\tjoined from %s; none\n' "${OLD:0:12}" "${OLD:0:12}" > "$T/want"
is "a pure join carries the answers over, the newest of each" "$(cat "$REC/$NEW")" "$(cat "$T/want")"
nothing() { is "$1: refused" "$rc" 1; has "$1: the reason" "$out" "$2"; is "$1: nothing is carried over" "$(cat "$REC/$3" 2>/dev/null)" ""; }
rm "${REC:?}"/*; rr join "$OLD"; nothing "an old version without answers" "has no answer in the record" "$NEW"
printf 'reader\tm1\tnone\n' > "$REC/$OLD"
put app.txt $'1\nmine\n3\n4\n5\n6\n7\n8\nmore'; MORE="$(g rev-parse HEAD)"; head "$MORE"; rr join "$OLD"; nothing "one more commit" "is no join with main" "$MORE"
g checkout -qB hand "$OLD"; g merge -q --no-commit main; echo sneaked > "$W/other.txt"; g add other.txt; g commit -qm join; HAND="$(g rev-parse HEAD)"
head "$HAND"; rr join "$OLD"; nothing "a join with something added" "changed by hand" "$HAND"
g checkout -qB side main~1; put new.txt x; g checkout -qB wrong "$OLD"; g merge -q --no-edit side; WRONG="$(g rev-parse HEAD)"
head "$WRONG"; rr join "$OLD"; nothing "a join with another branch" "is no join with main" "$WRONG"
head "$NEW"; rr join "$MORE"; nothing "a version that is not earlier" "no earlier version" "$NEW"
rr join "$NEW"; nothing "the version itself" "no earlier version" "$NEW"
g checkout -q main; put app.txt $'1\nmine\n3\n4\n5\n6\n7\n8\n9'; g push -q origin main; g checkout -qB taken "$OLD"; g merge -q --no-edit main; TAKEN="$(g rev-parse HEAD)"
head "$TAKEN"; rr join "$OLD"; nothing "a change that main took meanwhile" "not the same after the join" "$TAKEN"

for b in reader judge; do has "$b.md asks for the line this program reads" "$(cat "$HERE/../../.claude/agents/$b.md")" "<40-digit commit> $b: none"; done

is "nothing is written to GitHub" "$(grep -cE ' (-f|-F|-X|--raw-field|--field|--method|--input)' "$T/calls")" 0

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
