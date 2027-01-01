#!/usr/bin/env bash
# Promise: the merge service merges a handed-in change only at the noted version, with every check green and the lines its files need; else it hands it back once, and it says once when it stands still.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(cd "$(mktemp -d "${TMPDIR:?}/merge-green.XXXXXX")" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1: $2"; fails=$((fails + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] is not [$3]"; fi; }
there() { if [ -e "$2" ]; then ok "$1"; else bad "$1" "no $2"; fi; }
gone() { if [ ! -e "$2" ]; then ok "$1"; else bad "$1" "$2 is there"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "[$2] lacks [$3]" ;; esac; }

export HOME="$T/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
ORIGIN="$T/github.com/o/r.git" W="$T/main" Q="$HOME/.himmel/state/merge-green" INBOX="$HOME/.himmel/state/chief-inbox.tsv"
mkdir -p "$HOME/.himmel/state/cp" "$T/bin" "$T/gh" "$W/scripts/station-ops/units" "$W/scripts/ci" "$W/core/internal/guards" "$W/hooks"
S="$W/scripts/station-ops/merge-green.sh"
cp "$HERE/merge-green.sh" "$S" && cp "$HERE"/units/himmel-merge-green.* "$W/scripts/station-ops/units/" || exit 1

cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
# Answers from $GH_DIR with the real jq expression of the caller; a missing file is a GitHub that does not answer.
all="$*" jq=. n="$3"
while [ $# -gt 0 ]; do [ "$1" != --jq ] || jq="$2"; shift; done
[ ! -f "$GH_DIR/during" ] || [[ $all != "$(cat "$GH_DIR/during-what") "* ]] || bash "$GH_DIR/during"
give() { [ -f "$GH_DIR/$1" ] && jq -r "$jq" "$GH_DIR/$1"; }
case "$all" in
    "pr view "*) give "view.$n" ;;
    "pr checks "*) give "checks.$n" ;;
    "pr merge "*) echo "$all" >> "$GH_DIR/merged"; [ ! -f "$GH_DIR/no.$n" ] || { cat "$GH_DIR/no.$n" >&2; exit 1; } ;;
    *merge-async*) echo "$all" >> "$GH_DIR/merged" ;;
    *ci-trust-paths.txt*) cat "$GH_DIR/trust" ;;
    *pulls/*/files*) n="${all#*pulls/}"; give "files.${n%%/*}" ;;
    *) echo "unexpected: $all" >&2; exit 91 ;;
esac
GH
cat > "$T/bin/systemctl" <<'CTL'
#!/usr/bin/env bash
echo "systemctl $*" >> "$GH_DIR/calls"
CTL
cat > "$T/bin/loginctl" <<'CTL'
#!/usr/bin/env bash
cat "$GH_DIR/linger"
CTL
printf '#!/usr/bin/env bash\necho Linux\n' > "$T/bin/uname"
chmod +x "$T/bin/"*
export GH_DIR="$T/gh" PATH="$T/bin:$PATH"

git init -q --bare -b main "$ORIGIN" && git init -q -b main "$W" || exit 1
g() { git -C "$W" "$@"; }
g remote add origin "$ORIGIN"
printf '# protected\n\n^hooks/\n' > "$W/scripts/ci/ci-trust-paths.txt"
echo one > "$W/hooks/a.sh"; echo one > "$W/app.txt"
g add hooks app.txt
sums() { printf '%s %s hooks/a.sh\n' "$(sha256sum < "$W/hooks/a.sh" | cut -d' ' -f1)" "$(g hash-object "$W/hooks/a.sh")" > "$W/core/internal/guards/ported.sha256"; }
sums; g add -A && g commit -qm base && g push -q origin main
cp "$W/scripts/ci/ci-trust-paths.txt" "$T/gh/trust"

H=1111111111111111111111111111111111111111
N=2222222222222222222222222222222222222222
LINES=$'reader m1: none\njudge m2: none'
GREEN='[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"},{"name":"docs","bucket":"skipping"}]'
view() { printf '{"state":"%s","headRefOid":"%s","mergeable":"%s","baseRefName":"%s","reviewDecision":"%s"}\n' "${1:-OPEN}" "${2:-$H}" "${3:-MERGEABLE}" "${4:-main}" "${5:-}" > "$T/gh/view.7"; }
fresh() {
    rm -rf "$Q" "$INBOX" "$T/gh/merged" "$T/gh/no.7" "$T/gh/during" "$HOME/.himmel/state/cp/off.pr-7"
    mkdir -p "$Q"; : > "$Q/holds"; : > "$T/gh/merged"
    printf '%s\n%s\n' "$H" "$LINES" > "$Q/7"
    view; echo "$GREEN" > "$T/gh/checks.7"; echo '[{"filename":"app.txt"}]' > "$T/gh/files.7"
}
stays() { there "$1: stays handed in" "$Q/7"; gone "$1: nothing said" "$INBOX"; }
round() { out="$(bash "$S" run 2>&1)"; rc=$?; }
merges() { round; is "$1: merges at the noted version" "$(cat "$T/gh/merged")" "pr merge 7 --repo o/r --squash --match-head-commit $H"; }
comes_back() {
    round; round
    is "$1: nothing merged" "$(cat "$T/gh/merged")" ""
    is "$1: told once" "$(grep -c . "$INBOX" 2>/dev/null)" 1
    has "$1: the reason" "$(cat "$INBOX" 2>/dev/null)" "$2"
    there "$1: lies in back" "$Q/back/7"
    gone "$1: no longer handed in" "$Q/7"
}
waits() {
    round
    is "$1: nothing merged" "$(cat "$T/gh/merged")" ""
    stays "$1"
    is "$1: the round's code" "$rc" "${2:-0}"
}

fresh; merges "green"
stays "green, until GitHub says merged"
view MERGED; round; there "merged: lies in done" "$Q/done/7"
fresh; echo 'guard reader m3: none' >> "$Q/7"; echo '[{"filename":"hooks/a.sh"}]' > "$T/gh/files.7"; merges "protected file with a guard reader"
fresh; echo 7 > "$Q/only"; merges "on the only list"

fresh; printf '%s\njudge m2: none\n' "$H" > "$Q/7"; comes_back "no reader" "'reader <model>: none'"
fresh; printf '%s\nreader m1: none\n' "$H" > "$Q/7"; comes_back "no judge" "'judge <model>: none'"
fresh; printf '%s\nreader m1: 2 findings\njudge m2: none\n' "$H" > "$Q/7"; comes_back "a reader with findings" "'reader <model>: none'"
fresh; printf '%s\n%s\n' "${H%1}" "$LINES" > "$Q/7"; comes_back "a short version" "full version"
fresh; echo 7 > "$Q/holds"; comes_back "on the hold list" "hold list"
fresh; : > "$HOME/.himmel/state/cp/off.pr-7"; comes_back "switched off by number" "hold list"
fresh; view OPEN "$N"; comes_back "a new version" "new version $N"
fresh; view OPEN "$H" MERGEABLE other; comes_back "another base" "not to main"
fresh; view OPEN "$H" MERGEABLE main CHANGES_REQUESTED; comes_back "a review asks for changes" "asks for changes"
fresh; view OPEN "$H" CONFLICTING; comes_back "a clash" "clashes with main"
fresh; view CLOSED; comes_back "closed" "is closed"
fresh; echo '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"},{"name":"x","bucket":"fail"},{"name":"y","bucket":"cancel"}]' > "$T/gh/checks.7"; comes_back "red checks" "2 checks are red"
fresh; echo '[{"name":"tests","bucket":"pass"}]' > "$T/gh/checks.7"; comes_back "no lint job" "older than the lint job"
fresh; echo '[{"filename":"hooks/a.sh"}]' > "$T/gh/files.7"; comes_back "protected file" "protected file hooks/a.sh"
fresh; echo '[{"filename":"b.sh","previous_filename":"hooks/a.sh"}]' > "$T/gh/files.7"; comes_back "protected file moved away" "protected file hooks/a.sh"
fresh; echo 'GraphQL: no rights' > "$T/gh/no.7"; round; has "refused by GitHub: told" "$(cat "$INBOX")" "GitHub refused: GraphQL: no rights"

during() { echo "$1" > "$T/gh/during-what"; cat > "$T/gh/during"; }
fresh; view OPEN "$N"; during "pr view" <<< "printf '%s\n%s\n' $N '$LINES' > '$Q/7'"; round
stays "handed in again during the round"; is "handed in again during the round: the new version lies there" "$(head -n 1 "$Q/7")" "$N"
rm "$T/gh/during"; round; has "and the next round merges it" "$(cat "$T/gh/merged")" "--match-head-commit $N"
fresh; view MERGED; during "pr view" <<< "printf '%s\n%s\n' $N '$LINES' > '$Q/7'"; round; stays "handed in again, the old version is merged"
fresh; during "pr checks" <<< "echo 7 > '$Q/holds'"; comes_back "a hold set during the round" "hold list"

fresh; echo '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pending"},{"name":"x","bucket":"fail"}]' > "$T/gh/checks.7"; waits "a check still runs"
fresh; echo '[{"name":"lint","bucket":"pass"}]' > "$T/gh/checks.7"; waits "no test result yet"
fresh; echo 8 > "$Q/only"; waits "another one is on the only list"
fresh; rm "$T/gh/view.7"; waits "GitHub does not answer" 75
fresh; rm "$T/gh/files.7"; waits "the files cannot be read" 75
fresh; echo '[]' > "$T/gh/files.7"; waits "an empty list of files" 75
fresh; echo '# empty' > "$T/gh/trust"; waits "an empty list of protected paths" 75
cp "$W/scripts/ci/ci-trust-paths.txt" "$T/gh/trust"
fresh; rm "$Q/holds"; waits "no hold list" 1
fresh; echo 'X is not mergeable: the base branch policy' > "$T/gh/no.7"; round; stays "not mergeable yet"
fresh; echo 'this is part of a stack' > "$T/gh/no.7"; round
has "a stack: asked the other way at the noted version" "$(cat "$T/gh/merged")" "merge-async -f merge_method=squash -f sha=$H"

ended() { SERVICE_RESULT="$1" EXIT_STATUS="$2" bash "$S" ended; }
said() { grep -c . "$INBOX" 2>/dev/null; }
fresh; ended timeout TERM; ended timeout TERM
is "a failed round is told once" "$(said)" 1
ended success 0; ended exit-code 1; is "and again after a good round between" "$(said)" 2
fresh; ended success 0; ended exit-code 75; is "GitHub silent for a moment: nothing said" "$(said)" ""
touch -t 202001010000 "$Q/last-round"; ended exit-code 75; ended exit-code 75; is "GitHub silent for over 15 minutes: told once" "$(said)" 1

change() { g checkout -qB "pr$1" main && echo "$3" > "$W/$2" && { [ -z "${4:-}" ] || sums; } && g add -A && g commit -qm "$1" && g push -qf origin "HEAD:refs/pull/$1/head" && V="$(g rev-parse HEAD)" && g checkout -q main; }
add() { out="$(bash "$S" add "$@" 2>&1)"; rc=$?; }
refused() { is "add, $1: refused" "$rc" 1; has "add, $1: the reason" "$out" "$2"; gone "add, $1: no note" "$Q/$3"; }
fresh; mkdir -p "$Q/back"; : > "$Q/back/21"
change 21 app.txt two; add 21 "$V" m1 m2
is "add: the note" "$(cat "$Q/21")" "$V"$'\n'"$LINES"
gone "add: no longer in back" "$Q/back/21"
add 21 "$H" m1 m2; has "add, another version: the reason" "$out" "its version is $V"
change 22 hooks/a.sh two sums; add 22 "$V" m1 m2; refused "protected file" "hooks/a.sh needs a guard reader" 22
add 22 "$V" m1 m2 m3; has "add, with a guard reader: the line" "$(cat "$Q/22")" "guard reader m3: none"
change 23 hooks/a.sh three; add 23 "$V" m1 m2 m3; refused "worse sums" "worse than main's" 23
change 24 app.txt four; echo five > "$W/app.txt"; g commit -qam later; g push -q origin main
add 24 "$V" m1 m2; refused "a clash" "clashes with main" 24

U="$HOME/.config/systemd/user"
g worktree add -q --detach "$T/side" main
echo no > "$T/gh/linger"; rm -rf "$Q"
out="$(bash "$T/side/scripts/station-ops/merge-green.sh" arm 2>&1)"; rc=$?
is "arm: done" "$rc" 0
has "arm: runs the main checkout's program, also from a worktree" "$(cat "$U/himmel-merge-green.service")" "ExecStart=/usr/bin/env bash $W/scripts/station-ops/merge-green.sh run"
has "arm: each round is followed by its report" "$(cat "$U/himmel-merge-green.service")" "ExecStopPost=/usr/bin/env bash $W/scripts/station-ops/merge-green.sh ended"
has "arm: the timer starts with the computer" "$(cat "$U/himmel-merge-green.timer")" "WantedBy=timers.target"
has "arm: the timer is on for good" "$(cat "$T/gh/calls")" "systemctl --user enable --now himmel-merge-green.timer"
has "arm: says that it waits for a sign-in" "$out" "loginctl enable-linger"
has "arm: says that the hold list is missing" "$out" "write the hold list"
out="$(bash "$S" disarm 2>&1)"
gone "disarm: the service file is gone" "$U/himmel-merge-green.service"
gone "disarm: the timer file is gone" "$U/himmel-merge-green.timer"

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
