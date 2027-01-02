#!/usr/bin/env bash
# Promise: landed-at.sh gives the time the pull request was merged where the commit's own time cannot tell, and asks GitHub only there.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/landed-at.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
is() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] is not [$3]"; fails=$((fails + 1)); fi; }

cat > "$T/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$ASKED"
while [ $# -gt 0 ]; do [ "$1" != --jq ] || jq="$2"; shift; done
[ -f "$ANSWER" ] && jq -r "$jq" "$ANSWER"
GH
export LANDED_AT_GH="$T/gh" ASKED="$T/asked" ANSWER="$T/answer"
git init -q "$T/r" || exit 1
commit() { GIT_COMMITTER_DATE="@$1 +0000" git -C "$T/r" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "$2"; }
at() { : > "$ASKED"; bash "$HERE/landed-at.sh" "$T/r" HEAD "$1"; }
asked() { grep -c . "$ASKED"; }

BUILT=1798884000 MERGED=1798885800
answer() { printf '{"merged_at":"2027-01-02T10:30:00Z","merge_commit_sha":"%s"}\n' "$1" > "$ANSWER"; }
commit "$BUILT" "fix: [ACME-1] one (#77)"
answer "$(git -C "$T/r" rev-parse HEAD)"
is "built before the limit: the merge time of the pull request" "$(at $((BUILT + 600)))" "$MERGED"
is "it asks for the number in the title, and keeps the answer" "$(cut -d' ' -f1-4 "$ASKED")" "api --cache 720h repos/{owner}/{repo}/pulls/77"
is "built in the same second as the limit: asked too" "$(at "$BUILT")" "$MERGED"
is "built after the limit: its own time" "$(at $((BUILT - 1)))" "$BUILT"
is "built after the limit: GitHub is not asked" "$(asked)" 0
is "built a day before the limit: its own time" "$(at $((BUILT + 86400)))" "$BUILT"
is "built a day before the limit: GitHub is not asked" "$(asked)" 0
is "a second less than a day: asked" "$(at $((BUILT + 86399)))" "$MERGED"
is "a stray GIT_DIR does not change the repository" "$(GIT_DIR="$T/none" at $((BUILT + 600)))" "$MERGED"
answer 0123456789abcdef0123456789abcdef01234567
is "the pull request in the title became another commit: its own time" "$(at $((BUILT + 600)))" "$BUILT"
printf '{"merged_at":null,"merge_commit_sha":"%s"}\n' "$(git -C "$T/r" rev-parse HEAD)" > "$ANSWER"
is "GitHub knows no merge time: its own time" "$(at $((BUILT + 600)))" "$BUILT"
rm "$ANSWER"
is "GitHub does not answer: its own time" "$(at $((BUILT + 600)))" "$BUILT"
commit "$BUILT" "fix: [ACME-1] after (#77) by hand"
is "no number at the end of the title: its own time" "$(at $((BUILT + 600)))" "$BUILT"
is "no number at the end of the title: GitHub is not asked" "$(asked)" 0
bash "$HERE/landed-at.sh" "$T/r" 0123456789abcdef0123456789abcdef01234567 "$BUILT" > "$T/out" 2>/dev/null
is "an unknown commit: an error and no time" "$? $(cat "$T/out")" "2 "

[ "$fails" = 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
