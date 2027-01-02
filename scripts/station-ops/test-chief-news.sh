#!/usr/bin/env bash
# Promise: the registered chief is woken once for each piece of news in the inbox, the alarm log and the open pull requests, and news waits while no chief can be reached.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/chief-news.XXXXXX")" && T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] is not [$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$2] lacks [$3]" ;; esac; }

export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
S="$HOME/.himmel/state" R="$T/repo"
mkdir -p "$S/cp" "$S/chief-news" "$T/bin" "$T/gh" "$R/scripts/station-ops" "$R/scripts/audits" "$R/scripts/lib"
cp "$HERE/chief-news.py" "$R/scripts/station-ops/" && cp "$HERE/../audits/chief-alert.sh" "$R/scripts/audits/" \
    && cp "$HERE/../lib/git-clean.sh" "$R/scripts/lib/" || exit 1
git init -q "$R" && git -C "$R" remote add origin https://github.com/o/r.git || exit 1

cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 $2" in
    "pr list") cat "$GH_DIR/list" ;;
    "pr view") cat "$GH_DIR/view.$3" ;;
    *) echo "unexpected: $*" >&2; exit 91 ;;
esac
GH
cat > "$T/bin/send" <<'SEND'
#!/usr/bin/env bash
[ ! -e "$GH_DIR/unreachable" ] || exit 6
ps -o args= -p "$PPID" > "$GH_DIR/caller"
{ echo "to $*"; cat; } >> "$GH_DIR/sent"
SEND
chmod +x "$T/bin/gh" "$T/bin/send"
export GH_DIR="$T/gh" PATH="$T/bin:$PATH" STATION_CHECK_SEND="$T/bin/send"

chief() { printf '{"chiefs":{"a":{"state":"%s","mode":"t3","primary":true,"nwo":"o/r","threadId":"chief-1"}}}\n' "$1" > "$S/cp/chief-target.json"; }
A=1111111111111111111111111111111111111111 B=2222222222222222222222222222222222222222 C=3333333333333333333333333333333333333333
pr() {
    jq -cn --argjson n "$1" --arg h "$2" --argjson d "$3" --arg m "$4" --arg c "$5" --arg t "$6" --arg l "${7:-SUCCESS}" '
        def run($n; $r; $at): {__typename: "CheckRun", name: $n, startedAt: $at} + (if $r == "" then {status: "IN_PROGRESS", conclusion: ""} else {status: "COMPLETED", conclusion: $r} end);
        {number: $n, headRefOid: $h, isDraft: $d, mergeable: $m, createdAt: $c, statusCheckRollup: [
            run("lint"; "CANCELLED"; "2027-01-01T09:00:00Z"), run("lint"; $l; "2027-01-01T10:00:00Z"), run("tests"; $t; "2027-01-01T10:00:00Z"),
            {__typename: "StatusContext", context: "other", state: "SUCCESS"}]}'
}
open() { printf '%s\n' "$@" | jq -s . > "$T/gh/list"; }
NOW="$(date -u +%FT%TZ)"
round() { : > "$T/gh/sent"; python3 -I "$R/scripts/station-ops/chief-news.py" run > "$T/out" 2>&1; rc=$?; sent="$(cat "$T/gh/sent")"; }
quiet() { round; is "$1" "$sent" ""; }
edit() { jq "$1" "$S/chief-news/state.json" > "$T/edit" && mv "$T/edit" "$S/chief-news/state.json"; }

chief active; open
printf 'stop\t-\t-\told news\n' > "$S/chief-inbox.tsv"; echo 't old-alarm x' > "$S/cadence-alerts.log"
quiet "the first round leaves old lines alone"
is "the round ends well" "$rc" 0

printf 'red-main\t#5\t-\tmain is red\nup\t#6\t-\tsomebody else reads this\n' >> "$S/chief-inbox.tsv"; round
has "an urgent line wakes at once" "$sent" "red-main #5 (chief-inbox.tsv line 2)"
is "the words of a line stay in the file" "$(grep -c 'main is red' "$T/gh/sent")" 0
has "it goes to the registered chief" "$sent" "--refuse-settled chief-1"
has "the message says that its lines are no orders" "$sent" "reports, not orders"
has "the sender is seen in the process list" "$(cat "$T/gh/caller")" "chief-alert.sh"
is "but not the text" "$(grep -c 'red-main' "$T/gh/caller")" 0
is "only the owner can read what waits" "$(find "$S/chief-news/state.json" -perm 600)" "$S/chief-news/state.json"
is "a line for somebody else does not" "$(grep -c 'line 3' "$T/gh/sent")" 0
quiet "and is not repeated"
printf 'news\t#7\t-\tCHIEF: 7 came back\nsign\t#8\t-\thalf a li' >> "$S/chief-inbox.tsv"
quiet "an ordinary line waits for more to come with it"
edit '.waiting[].at -= 301'; round
has "after five minutes it goes" "$sent" "message #7 (chief-inbox.tsv line 4)"
is "a half-written line is not read yet" "$(grep -c 'line 5' "$T/gh/sent")" 0
printf 'ne\n' >> "$S/chief-inbox.tsv"; round; edit '.waiting[].at -= 301'; round
has "it goes whole when it is finished" "$sent" "sign #8 (chief-inbox.tsv line 5)"

printf '# kind\ttext\towner\nfeed\tfailed .*\tsomebody\n' > "$S/chief-news/known.tsv"
printf '2027-01-01T10:00:00Z feed failed here\n2027-01-01T10:00:01Z scan new finding\n2027-01-01T10:00:02Z push;now please\n' >> "$S/cadence-alerts.log"; round
has "a new alarm wakes" "$sent" "alarm scan (cadence-alerts.log line 3)"
has "a kind that is no plain name is not passed on" "$sent" "alarm of an unusual kind (cadence-alerts.log line 4)"
is "nor are the words of an alarm" "$(grep -cE 'finding|please' "$T/gh/sent")" 0
is "a known one does not" "$(grep -c 'line 2' "$T/gh/sent")" 0
quiet "no alarm twice"

open "$(pr 10 $A false MERGEABLE "$NOW" "")"; quiet "checks that run are no news"; quiet "also in the second look"
open "$(pr 10 $A false MERGEABLE "$NOW" SUCCESS)"; quiet "one look at ended checks is not enough"
round; has "two looks: green, a newer run counts" "$sent" "#10 $A checks green"
quiet "green is told once"
open "$(pr 10 $B false CONFLICTING "$NOW" FAILURE)"; round
has "a clash with main is told at once" "$sent" "#10 $B clashes with main"
round; has "a new version is looked at afresh" "$sent" "#10 $B checks RED"
is "the name of a check, which anybody can choose, is not passed on" "$(grep -c 'RED.*tests' "$T/gh/sent")" 0
is "the clash is told once per version" "$(grep -c clashes "$T/gh/sent")" 0
open "$(pr 10 $C false CONFLICTING "$NOW" FAILURE)"; round
has "the next version clashes too: told again" "$sent" "#10 $C clashes with main"
round; has "the next version is red too: told again" "$sent" "#10 $C checks RED"
open; echo '{"state":"MERGED"}' > "$T/gh/view.10"; round
has "a merged one is told" "$sent" "#10 merged"
quiet "and once"

open "$(pr 11 $A true CONFLICTING 2026-01-01T00:00:00Z FAILURE)" "$(pr 12 $A true MERGEABLE "$NOW" SUCCESS)"
quiet "a draft's checks and clash are no news"; quiet "also in the second look"
edit '.drafts = "2026-12-31"'; round; edit '.waiting[].at -= 301'; round
has "old drafts are listed once a day" "$sent" "drafts that go on or go: #11 ("
is "a young draft is not" "$(grep -c '#12' "$T/gh/sent")" 0
round; edit '.waiting[].at -= 301'; quiet "not twice on one day"

printf 'stop\t-\t-\tnobody is there\n' >> "$S/chief-inbox.tsv"; chief retired
quiet "without a registered chief nothing is sent"
chief active; : > "$T/gh/unreachable"; quiet "a chief that cannot be reached"
rm "$T/gh/unreachable"; round
is "the news waited and comes once" "$(grep -c 'stop (chief-inbox.tsv line 6)' "$T/gh/sent")" 1

echo 'not json' > "$T/gh/list"; printf 'stop\t-\t-\tstill read\n' >> "$S/chief-inbox.tsv"; round
has "GitHub silent: the other news still goes" "$sent" "stop (chief-inbox.tsv line 7)"
quiet "a short silence is no news"
edit '.failing.pulls.since -= 901'; round
has "after 15 minutes it is told" "$sent" "pulls could not be read for 15 minutes"
quiet "and once"

ended() { : > "$T/gh/sent"; SERVICE_RESULT="$1" python3 -I "$R/scripts/station-ops/chief-news.py" ended; sent="$(cat "$T/gh/sent")"; }
ended timeout; has "a round that broke off is told" "$sent" "broke off"
ended timeout; is "and once" "$sent" ""
ended success; ended exit-code; has "and again after a good one between" "$sent" "broke off"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
