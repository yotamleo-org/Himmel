#!/usr/bin/env bash
# scripts/handover/chief-kit/test-cut-next-pre.sh - suite for cut-next-pre.sh
# A real fixture repository; gh, the Mac program, cut-tag.sh and sleep are stand-ins that log their calls.
# feature: install
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }
lacks()    { if grep -q -F -e "$3" <<< "$2"; then echo "FAIL - $1: output contains [$3]"; fails=$((fails+1)); else echo "ok - $1"; fi; }

R="$tmp/repo" CALLS="$tmp/calls"
export CALLS GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q --bare -b main "$tmp/origin.git"
git init -q -b main "$R" && git -C "$R" remote add origin "$tmp/origin.git"
for f in scripts/handover/cut-next-pre.sh scripts/handover/chief-kit/cut-next-pre.sh scripts/release/gen-release-notes.sh scripts/release/audience.json \
    scripts/lib/release_note.py scripts/lib/pr_user_summary.py scripts/lib/commit-class.sh scripts/lib/git-clean.sh; do
    mkdir -p "$R/$(dirname "$f")" && cp "$ROOT/$f" "$R/$f"
done
cat > "$R/scripts/handover/cut-tag.sh" <<'STUB'
echo "cut-tag $*" >> "$CALLS"
[ -z "${CUT_REFUSES:-}" ] || { echo "cut-tag: refusing - a check is red"; exit 4; }
STUB
cat > "$R/scripts/handover/chief-kit/cut-tag.sh" <<'STUB'
echo "tag program at the old path $*" >> "$CALLS"
STUB
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS"
case "$*" in
    *"--workflow release.yml"*) echo "${RELEASE_STATE-success}" ;;
    "run list"*) echo "${GREEN:--}" ;;
    "release view --json tagName"*) echo "${LATEST-v1.1.3-pre.2}" ;;
    "release view"*) echo https://example.invalid/release ;;
    *) exit 1 ;;
esac
STUB
cat > "$tmp/bin/mac" <<'STUB'
#!/usr/bin/env bash
echo "mac $*" >> "$CALLS"
[ "$1" != "${MAC_BAD:-}" ] || exit "${MAC_RC:-1}"
STUB
chmod +x "$tmp/bin/"*

commit() {
    mkdir -p "$R/$(dirname "$1")" && echo "$2" >> "$R/$1" && git -C "$R" add -A && git -C "$R" commit -q -m "$2" ${3:+-m "$3"} || exit 1
    git -C "$R" push -q origin main && git -C "$R" rev-parse HEAD
}
run() {
    : > "$CALLS"; : > "$tmp/report"; rc=0
    out=$(PATH="$tmp/bin:$PATH" GH_BIN="$tmp/bin/gh" bash "${CNP:-$R/scripts/handover/cut-next-pre.sh}" "$tmp/bin/mac" "$tmp/report" "$@" 2>&1) || rc=$?
    calls=$(cat "$CALLS") report=$(cat "$tmp/report")
}
no_tag() { lacks "$1: no tag" "$(grep '^cut-tag' <<< "$calls" | grep -v -- --dry-run)" "cut-tag"; }

printf '1.1.3\n' > "$R/VERSION"
tagged=$(commit README.md "chore: start")
git -C "$R" tag v1.1.2 && git -C "$R" tag v1.1.3-pre.1

rc=0; bash "$R/scripts/handover/cut-next-pre.sh" >/dev/null 2>&1 || rc=$?
check "no words: usage" "$rc" 2

GREEN=- run
check "no green run: rc 0" "$rc" 0
contains "no green run: says so" "$out" "no green run"
check "no green run: no line in the report" "$report" ""

GREEN=$tagged run
check "green run already tagged: rc 0" "$rc" 0
contains "green run already tagged: says so" "$out" "already in v1.1.3-pre.1"
no_tag "green run already tagged"

inner=$(commit scripts/ci/x.sh "fix: inner" $'## Release note\n- changed: Our own workshop is quicker.')
GREEN=$inner run
check "only inner changes: rc 0" "$rc" 0
contains "only inner changes: says so" "$out" "no change since v1.1.3-pre.1 that a user notices"
no_tag "only inner changes"

green=$(commit docs/setup/x.md "feat: seen" $'## Release note\n- new: You can see the\nboard.')
export GREEN=$green
run --dry-run
check "dry run: rc 0" "$rc" 0
contains "dry run: next number" "$out" "v1.1.3-pre.2: would be cut at $green"
contains "dry run: the wrapped line of a user's change" "$out" "- You can see the board."
lacks "dry run: the line of an inner change" "$out" "workshop"
contains "dry run: the inner change is counted" "$out" "1 merged change that you will not notice is not listed here."
lacks "dry run: no Mac" "$calls" "mac "
no_tag "dry run"
check "dry run: no line in the report" "$report" ""
CNP="$R/scripts/handover/chief-kit/cut-next-pre.sh" run --dry-run
check "old path forwards: rc 0" "$rc" 0
contains "old path forwards: the same tag" "$out" "v1.1.3-pre.2: would be cut at $green"
contains "old path forwards: the moved tag program is asked" "$calls" "cut-tag v1.1.3-pre.2 $green --dry-run"
lacks "old path forwards: the tag program at the old path is not asked" "$calls" "tag program at the old path"

run
check "cut: rc 0" "$rc" 0
contains "cut: clean install at the green commit" "$calls" "mac bare $green v1.1.3-pre.2"
contains "cut: update at the green commit" "$calls" "mac channel $green v1.1.3-pre.2"
check "cut: tagged once, last of all but the release" "$(grep -c "^cut-tag v1.1.3-pre.2 $green\$" <<< "$calls")" 1
check "cut: one line" "$(wc -l < "$tmp/report" | tr -d ' ')" 1
contains "cut: the line has tag, commit and address" "$report" "$(printf 'news\tv1.1.3-pre.2\t%s\tcut-next-pre: is out and the Latest release: https://example.invalid/release' "$green")"

for case in bare channel; do
    MAC_BAD=$case run
    check "$case fails: rc 1" "$rc" 1
    no_tag "$case fails"
    contains "$case fails: the line says why" "$report" "no pre-release: throwaway Macs"
done
MAC_BAD=channel MAC_RC=3 run
no_tag "no Mac free"
contains "no Mac free: the line gives the code" "$report" "from the last full release with 3"

CUT_REFUSES=1 run
check "tag program refuses: rc 1" "$rc" 1
contains "tag program refuses: its words" "$report" "a check is red"
lacks "tag program refuses: no Mac started" "$calls" "mac "

RELEASE_STATE=failure run
check "release job red: rc 1" "$rc" 1
contains "release job red: the line says so" "$report" "its release job ended with 'failure'"
RELEASE_STATE='' run
check "release job silent: rc 1" "$rc" 1
contains "release job silent: the line says so" "$report" "no answer in 15 minutes"
LATEST=v1.1.2 run
check "another release is the Latest: rc 1" "$rc" 1
contains "another release is the Latest: the line names it" "$report" "a new user gets 'v1.1.2'"

contains "the full run counts" "$calls" "--workflow ci.yml"
full=$(commit .github/workflows/main-full.yml "ci: full run")
GREEN=$full run
lacks "main-full.yml on main only counts merges" "$calls" "--workflow main-full.yml"

written=$(commit docs/release/v1.1.3-pre.2-notes.md "docs: notes by hand")
GREEN=$written run
check "notes by hand: rc 0" "$rc" 0
lacks "notes by hand: none made" "$out" "You can see the board"

git -C "$R" tag v1.1.3 "$green"
GREEN=$written run
check "version is out: rc 1" "$rc" 1
contains "version is out: the line says so" "$report" "VERSION on main has to go up first"

[ "$fails" -eq 0 ] && echo "PASS" && exit 0
echo "$fails failed"; exit 1
