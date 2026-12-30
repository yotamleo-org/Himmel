#!/usr/bin/env bash
# evidence: the ready check keeps a recording of an earlier head over a clean merge of main, and refuses it over a merge that was altered by hand
# verify: fix
# mutate: scripts/handover/chief-kit/ready-check.sh::go_clean_main_merge "$PWD" "$1" "$SHA"
# not-shown: the lane verdict point on the same walk, covered by scripts/handover/chief-kit/test-ready-check-l.sh (https://github.com/yotamleo-org/Himmel)
# not-shown: a real pull request on GitHub; the answers of gh are made up (https://github.com/cli/cli is not run)
set -u

kit="scripts/handover/chief-kit"
[ -f "$kit/tests/testlib-ready-check.sh" ] || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

bash -c '
. "$(dirname "$0")/tests/testlib-ready-check.sh"
P="$SHA"
mk() { git -C "$REPO" commit-tree "$@" </dev/null; }
tree_with() {
    rm -f "$tmp/idx"
    GIT_INDEX_FILE="$tmp/idx" git -C "$REPO" read-tree "$1"
    blob=$(printf "%s\n" "$3" | git -C "$REPO" hash-object -w --stdin)
    GIT_INDEX_FILE="$tmp/idx" git -C "$REPO" update-index --add --cacheinfo "100644,$blob,$2"
    GIT_INDEX_FILE="$tmp/idx" git -C "$REPO" write-tree
}
M0=$(git -C "$REPO" rev-parse "$P^")
M1=$(mk -m "chore: main moves" -p "$M0" "$(tree_with "$M0" main.txt a)")
ONE=$(mk -m "Merge main" -p "$P" -p "$M1" "$(git -C "$REPO" merge-tree --write-tree "$P" "$M1" | head -n 1)")
BYTE=$(mk -m "Merge main" -p "$P" -p "$M1" "$(tree_with "$ONE" docs/fixture.md altered)")
git -C "$REPO" push -qf origin "$M1:refs/heads/main"
git -C "$REPO" update-ref refs/remotes/origin/main "$M1"
mkdir -p "$tmp/ev-mirror" "$tmp/evbin"
printf "## Proof\n\nRun the suite and read the output.\n" > "$tmp/ev-mirror/$KP-100.md"
jq -n --arg b "$(printf "before and after\n[manifest.json](u) sha256 \140%064d\140\n\n<!-- himmel:evidence-%s -->\n" 7 "$P")" \
    "[{author_association:\"MEMBER\",html_url:\"https://example.invalid/c/1\",body:\$b}]" > "$tmp/ev.json"
printf "%s\n" "#!/usr/bin/env bash" "case \"\$*\" in" "    \"api repos/\"*\"/issues/\"*\"/comments\"*) cat \"$tmp/ev.json\"; exit 0 ;;" "esac" "exec \"$tmp/bin/gh\" \"\$@\"" > "$tmp/evbin/gh"
chmod +x "$tmp/evbin/gh"
export STUB_OR_BASE_SHA="$M1" PATH="$tmp/evbin:$PATH"
line() { SHA="$1"; reset_stubs; RUN_JIRA_MIRROR="$tmp/ev-mirror" run 2>&1 | grep -m1 -F "] 25. "; }
clean=$(line "$ONE")
byte=$(line "$BYTE")
echo "clean merge of main: $clean"
echo "merge altered by hand: $byte"
[[ $clean == "[PASS] 25. "*"recorded at $P"* && $byte == "[FAIL] 25. "* ]] || { echo "EVIDENCE-CLAIM fails: the two lines above"; exit 1; }
echo "EVIDENCE-CLAIM holds"
' "$PWD/$kit/evidence-14473"
