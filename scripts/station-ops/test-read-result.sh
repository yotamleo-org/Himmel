#!/usr/bin/env bash
# Promise: a version is marked on GitHub only with what its reviewers themselves said about exactly that version, and "read-and-judged" only when all that the change needs is there.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(cd "$(mktemp -d "${TMPDIR:?}/read-result.XXXXXX")" && pwd -P)" || exit 1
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
all="$*" jq=. path="$2" name="" text=""
while [ $# -gt 0 ]; do
    case "$1" in --jq) jq="$2" ;; context=*) name="${1#*=}" ;; description=*) text="${1#*=}" ;; esac
    shift
done
case "$all" in
    "pr view "*) cat "$GH_DIR/view" ;;
    "repo view "*) echo o/r ;;
    *ci-trust-paths.txt*) cat "$GH_DIR/trust" ;;
    *"/compare/main..."*.filename*) echo "${path##*...}" > "$GH_DIR/asked"; jq '{files: .}' "$GH_DIR/files" | jq -r "$jq" ;;
    *"/pulls/5/commits "*) jq -Rs '[{commit: {message: .}}]' "$GH_DIR/message" | jq -r "$jq" ;;
    *"/compare/main..."*) v="${path##*...}"; jq -r "$jq" "$GH_DIR/size.${v:0:4}" ;;
    *"/statuses/"*) printf '%s\t%s\t%s\n' "${path##*/}" "$name" "$text" >> "$GH_DIR/marks" ;;
    *"/commits/"*"/status?"*) v="${path#*/commits/}"; grep "^${v%%/*}" "$GH_DIR/marks" | jq -Rn '[inputs | split("\t") | {context: .[1], description: .[2], state: "success"}] | group_by(.context) | map(last) | {statuses: .}' ;;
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
fresh() { : > "$T/marks"; at "$A"; echo '[{"filename":"app.txt"}]' > "$T/files"; }
rr() { out="$(python3 -I "$W/scripts/station-ops/read-result.py" 5 "$@" 2>&1)"; rc=$?; marked="$(cut -f2 "$T/marks" | tr '\n' ' ')"; }
refused() { is "$1: refused" "$rc" 1; has "$1: the reason" "$out" "$2"; is "$1: nothing is marked" "$marked" ""; }
printf '# list\n^hooks/\n' > "$T/trust"
printf 'feat: x\n\nCo-Authored-By: Claude Opus 5.6 <a@example.invalid>\n' > "$T/message"
echo '{"files":[{"changes":30},{"changes":10}]}' > "$T/size.aaaa"; echo '{"files":[{"changes":25}]}' > "$T/size.bbbb"

say r1 claude-fable-5-2 assistant "$B reader: 2 findings"
say r1 claude-fable-5-2 user "look again"
say r1 claude-fable-5-2 assistant "The repair is right."$'\n'"left over: an old fault"$'\n'"$A reader: none"
say j1 claude-sonnet-5-6 assistant "none"$'\n'"$A judge: none"

fresh; rr reader r1
is "a reader's none marks the version" "$(cat "$T/marks")" "$A"$'\t'"reader"$'\t'"claude-fable-5-2: none; lines 25 at first reading, 40 now; round 2"
has "and the judge is still missing" "$out" "not yet read-and-judged: judge missing"
rr judge j1; is "reader and judge: read and judged" "$marked" "reader judge read-and-judged "

fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/files"; rr reader r1; rr judge j1
is "a protected path needs the guard reader too" "$marked" "reader judge "
has "and says which path" "$out" "guard reader missing (hooks/a.sh is protected)"
is "the changed paths are those of the marked version" "$(cat "$T/asked")" "$A"
fresh; jq -n '[range(300) | {filename: "f\(.)"}]' > "$T/files"; rr reader r1; rr judge j1
is "as many files as GitHub names at most: needs the guard reader" "$marked" "reader judge "
fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/files"; rr reader r1; rr judge j1
say g1 gpt-6.2-sol assistant "$A guard reader: none"; rr guard g1
is "with the guard reader it is read and judged" "$marked" "reader judge guard reader read-and-judged "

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
fresh; rr reader accepted; refused "free text, which GitHub would show to everybody" "the chief's thread has no line"
say c1 claude-opus-5-6 assistant "$A reader accepted: notes/private.md:2"
fresh; rr reader accepted; refused "a place outside the change" "in no file of this change"
say c1 claude-opus-5-6 assistant "$A reader accepted: app.txt:2"
fresh; rr reader accepted
is "a point the chief accepted is named" "$(cut -f2,3 "$T/marks")" "reader"$'\t'"accepted by the chief: app.txt:2"

git init -q --bare -b main "$T/origin.git" && git init -q -b main "$W" || exit 1
g() { git -C "$W" "$@"; }
put() { printf '%s\n' "$2" > "$W/$1" && g add "$1" && g commit -qm "$1"; }
g remote add origin "$T/origin.git"
put app.txt $'1\n2\n3\n4\n5\n6\n7\n8\n9'; put other.txt one; g push -q origin main
g checkout -qb change; put app.txt $'1\nmine\n3\n4\n5\n6\n7\n8\n9'; OLD="$(g rev-parse HEAD)"
g checkout -q main; put other.txt two; g push -q origin main
g checkout -q change; g merge -q --no-edit main; NEW="$(g rev-parse HEAD)"
head() { at "$1"; g push -qf origin "$1:refs/pull/5/head"; }
fresh; head "$NEW"; printf '%s\treader\tm1: none\n%s\tjudge\tm2: none\n%s\tread-and-judged\tx\n' "$OLD" "$OLD" "$OLD" > "$T/marks"; rr join "$OLD"
printf 'reader\tjoined from %s; m1: none\njudge\tjoined from %s; m2: none\nread-and-judged\treader, judge at this version\n' "${OLD:0:12}" "${OLD:0:12}" > "$T/want"
is "a pure join carries the marks over" "$(grep "^$NEW" "$T/marks" | cut -f2,3 | sort)" "$(sort "$T/want")"
nothing() { is "$1: refused" "$rc" 1; has "$1: the reason" "$out" "$2"; is "$1: nothing is carried over" "$(grep -c "^$3" "$T/marks")" 0; }
: > "$T/marks"; rr join "$OLD"; nothing "an old version without marks" "has no marks" "$NEW"
printf '%s\treader\tm1: none\n' "$OLD" > "$T/marks"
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

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
