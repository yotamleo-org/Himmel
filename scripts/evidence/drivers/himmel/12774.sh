#!/usr/bin/env bash
# evidence: internal Himmel PRs get no App trigger, and a local adapter parses CLI findings but refuses a private corpus
# verify: fix
# mutate: scripts/cr/coderabbit-local.mjs::if (verdict !== 'allow') return result('unavailable', 'egress-refused', { corpus });
set -u
# not-shown: a live CodeRabbit CLI review (https://docs.coderabbit.ai/cli/reference.md) or a real App comment on a GitHub PR

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE LUNA_VAULT LUNA_VAULT_PATH HANDOVER_DIR CR_TRIGGER_SUPPRESS
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12774.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" "$w/own/scripts" "$w/private" || fail "fixture folders"
export HOME="$w/home" CR_TRIGGER_LEDGER_PATH="$w/ledger" CR_TRIGGER_REPOS="yotamleo-org/Himmel" PR_POLL_STATE_DIR="$w/poll"  # env-literal-ok: fixture identity of the one suppressed repo
export POSTS="$w/posts" CALLS="$w/calls" PATH="$w/bin:$PATH"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *isCrossRepository*) echo false ;;
    *headRefOid*) echo feedface00012774 ;;
    "pr comment"*) echo posted >> "$POSTS" ;;
esac
exit 0
STUB
cat > "$w/bin/coderabbit" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$CALLS"
if [ "$1" = usage ]; then
    echo '{"type":"status","phase":"usage","includedReviews":{"state":"available","remaining":5}}'
    exit 0
fi
if [ -f "$HOME/clean" ]; then
    echo '{"type":"complete","status":"review_completed","findings":0,"gate":{"status":"passed"}}'
    exit 0
fi
echo '{"type":"finding","severity":"major","fileName":"a.txt","title":"t","codegenInstructions":"fix it"}'
echo '{"type":"complete","status":"review_completed","findings":1,"gate":{"status":"blocked"}}'
exit 2
STUB
chmod +x "$w/bin/gh" "$w/bin/coderabbit" || fail "fixture stubs"

payload='{"tool_name":"Bash","tool_input":{"command":"gh pr create --base main"},"tool_response":{"stdout":"https://github.com/yotamleo-org/Himmel/pull/7000"}}'  # env-literal-ok: fixture identity of the one suppressed repo
printf '%s' "$payload" | bash "$tree/scripts/hooks/trigger-cr-on-pr-create.sh" >/dev/null 2>&1 || fail "the create hook exited nonzero"
posts=0
[ ! -f "$POSTS" ] || posts=$(wc -l < "$POSTS")
echo "App trigger comments on an internal PR: $((posts))"
[ "$((posts))" = 0 ] || fail "an internal PR was sent the App trigger"

adapter=scripts/cr/coderabbit-local.mjs
[ -f "$tree/$adapter" ] || fail "no local CLI adapter"
cp -R "$tree/scripts/cr" "$tree/scripts/guardrails" "$tree/scripts/lib" "$tree/scripts/lanes" "$w/own/scripts/" || fail "fixture copy"

repo() {
    local dir=$1
    git init -q -b main "$dir" || return 1
    git -C "$dir" config user.name t && git -C "$dir" config user.email t@localhost || return 1
    git -C "$dir" config core.hooksPath /dev/null || return 1
    git -C "$dir" add -A && git -C "$dir" commit -qm base --allow-empty || return 1
    git -C "$dir" checkout -qb feat || return 1
    echo change > "$dir/a.txt"
    git -C "$dir" add a.txt && git -C "$dir" commit -qm change
}
repo "$w/own" || fail "himmel fixture repo"
repo "$w/private" || fail "private fixture repo"
git -C "$w/own" remote add origin "https://github.com/yotamleo-org/Himmel.git" || fail "fixture origin"  # env-literal-ok: fixture identity of the one suppressed repo

rc=0
out=$(cd "$w/private" && node "$w/own/$adapter" --base main) || rc=$?
echo "private corpus: exit $rc: $out"
[ "$rc" = 4 ] && [[ $out == *'"reason":"egress-refused"'* ]] && [ ! -e "$CALLS" ] || fail "a private corpus reached the CLI"

rc=0
out=$(cd "$w/own" && node "$w/own/$adapter" --base main) || rc=$?
echo "himmel-code: exit $rc: $out"
[ "$rc" = 2 ] && [[ $out == *'"outcome":"completed"'* ]] && [[ $out == *'"severity":"major","fileName":"a.txt"'* ]] \
    || fail "the mocked finding was not parsed"

: > "$HOME/clean"
git -C "$w/own" commit -qm clean --allow-empty || fail "fixture commit"
rc=0
out=$(cd "$w/own" && node "$w/own/$adapter" --base main) || rc=$?
echo "clean diff: exit $rc: $out"
[ "$rc" = 0 ] && [[ $out == *'"outcome":"completed"'* ]] && [[ $out == *'"findings":[]'* ]] || fail "a clean diff did not pass"
echo "EVIDENCE-CLAIM holds"
