#!/usr/bin/env bash
# Promise: a merged PR is taken back without judge or recording only when the head is proven from Git to be its exact reverse and touches nothing covered.
# shellcheck disable=SC2016,SC2034
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"
export ARMAUTOMERGE=1

TB="$SCRIPT_DIR/take-back.sh"
T="$MOG_SUITE_TMP/take-back"
mkdir -p "$T/bin" "$T/root/.locks/go" || exit 1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
printf '#!/usr/bin/env bash\ncase "$1 $2" in\n "repo view") printf owner/repo ;;\n "pr view") cat "%s/view" ;;\n *) exit 91 ;;\nesac\n' "$T" > "$T/bin/gh"
chmod +x "$T/bin/gh"

g() { git -C "$W" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
put() { mkdir -p "$(dirname "$W/$1")" && printf '%s\n' "$2" > "$W/$1" && g add -A && g commit -qm "$3"; }
new_repo() {
    W="$T/$1"
    git init -q --bare -b main "$W.git" && git init -q -b main "$W" || return 1
    g remote add origin "$W.git" || return 1
    mkdir -p "$W/scripts/ci"
    printf '%s\n' '^\.github/' '^scripts/ci/' '^scripts/handover/merge-on-green\.sh$' > "$W/scripts/ci/ci-trust-paths.txt"
    put app.txt one base && put other.txt one other && put .github/workflows/ci.yml 'env: {}' wf
}
merge_of() {
    put "$1" "$2" 'broken change' || return 1
    MERGE=$(g rev-parse HEAD)
    put other.txt two 'a later merge'
}
reversal() {
    g checkout -qb rev && g revert --no-edit "$MERGE" >/dev/null || return 1
    [ -z "${1:-}" ] || put extra.txt "$1" extra || return 1
    HEAD_SHA=$(g rev-parse HEAD)
    g checkout -q main && g push -q origin main rev
}
view() { printf 'ID\t%s\tmain\t%s\n' "${1:-MERGED}" "$MERGE" > "$T/view"; }
prove() { PATH="$T/bin:$PATH" TAKE_BACK_DIR="$W" bash "$TB" prove 12 "$HEAD_SHA" 2>&1; }
says() {
    local out
    out=$(prove)
    case "$out" in "$2"*) pass ;; *) fail "$1 (got: $out)" ;; esac
}
check_eq() { if [ "$2" = "$3" ]; then pass; else fail "$1 (got: $2, want: $3)"; fi; }
setup_case() {
    local name="$1" file="$2"
    new_repo "$name" || { fail "$name (setup: repo)"; return 1; }
    merge_of "$file" "${3:-broken}" || { fail "$name (setup: merge)"; return 1; }
    reversal "${4:-}" || { fail "$name (setup: reversal)"; return 1; }
    view
}
refused_case() {
    setup_case "$1" "$2"
    says "$1" "REFUSED $3:"
}

setup_case exact .github/workflows/ci.yml 'env: {}
env: {}'
says "an exact reversal of an older merge is proven, workflow file included" "ok $MERGE"
view OPEN
says "an unmerged PR cannot be taken back" "REFUSED not-merged:"

setup_case added app.txt broken sneaked
says "one added line" "REFUSED not-exact:"

setup_case later app.txt
put app.txt built-on-it later || fail "later (setup: commit)"
g push -q origin main || fail "later (setup: push)"
says "a later change builds on it" "REFUSED conflicts:"

setup_case gone app.txt
g revert --no-edit "$MERGE" >/dev/null || fail "gone (setup: revert)"
g push -q origin main || fail "gone (setup: push)"
says "main already lost the change" "REFUSED nothing-to-take-back:"

setup_case ciscript scripts/ci/check-x.sh
says "a CI script can be taken back although the trust list names it" "ok $MERGE"
refused_case trustlist scripts/ci/ci-trust-paths-core.txt protected
refused_case hook scripts/hooks/guard-x.sh protected
refused_case database scripts/state/schema.sql protected
refused_case mergeprog scripts/handover/merge-on-green.sh protected
refused_case plugin marketplace/plugins/p/skills/s.md plugin
refused_case codex .codex/codex-hook-adapter.sh protected
refused_case agents .agents/hooks.json protected
refused_case gohook core/internal/chain/chain.go protected
refused_case gophase scripts/himmel/phase-entry.sh protected

planted() {
    setup_case "$1" app.txt broken sneaked
    g checkout -qb fake "$MERGE^" || { fail "$1 (setup: branch)"; return 1; }
    put extra.txt sneaked fake || { fail "$1 (setup: commit)"; return 1; }
    FAKE=$(g rev-parse HEAD)
    g checkout -q main
}
planted replaced
g replace --graft "$MERGE" "$FAKE" || fail "replaced (setup: replace)"
says "a planted replacement ref does not fool the proof" "REFUSED not-exact:"
planted grafted
mkdir -p "$W/.git/info" && printf '%s %s\n' "$MERGE" "$FAKE" > "$W/.git/info/grafts"
says "a planted graft does not fool the proof" "REFUSED not-exact:"

setup_case go app.txt
go_take() { (cd "$W" && PATH="$T/bin:$PATH" HIMMEL_REPO="$W" HANDOVER_DIR="$T/root" bash "$SCRIPT_DIR/chief-kit/go.sh" "$@" 2>"$T/go.err"); }
gate() { (. "$SCRIPT_DIR/../lib/go-gate.sh" && go_takeback_gate 77 "$HEAD_SHA" "$T/root" owner/repo); }
file="$T/root/.locks/go/take-back.77.$HEAD_SHA"
out=$(go_take --take-back 12 --why 'main is red, nothing builds on it' 77 "$HEAD_SHA")
check_eq "go.sh writes the take-back approval ($(cat "$T/go.err"))" "$out" "$file"
check_eq "the approval verifies and names the merged PR" "$(gate)" 12
sed -i.bak 's/^why=.*/why=other words/' "$file"
if gate >/dev/null; then fail "an edited why line still verifies"; else pass; fi
if go_take --take-back 12 77 "$HEAD_SHA" >/dev/null; then fail "go.sh took a take-back with no why line"; else pass; fi
if HIMMEL_CONSOLE_LEG=1 go_take --take-back 12 --why x 77 "$HEAD_SHA" >/dev/null; then fail "a worker wrote a take-back approval"; else pass; fi

MERGED_HEAD=1111111111111111111111111111111111111111
M="$T/mog-root"
mkdir -p "$M/.locks/go" || exit 1
tb_anchor() {
    cp "$SCRIPT_DIR/../lib/git-clean.sh" "$1/scripts/lib/" || return 1
    printf '#!/usr/bin/env bash\n[ -z "${STUB_TB_REFUSE:-}" ] || { echo "REFUSED not-exact: stub"; exit 1; }\necho "ok m"\n' > "$1/scripts/handover/take-back.sh"
}
approve() {
    local mac
    mac=$(. "$SCRIPT_DIR/../lib/go-gate.sh" && go_key_ensure && go_msg_mac himmel-go-takeback-v1 "owner/repo|77|$MERGED_HEAD|12|$1") || return 1
    printf 'pr=77\nhead=%s\ntake-back=12\nwhy=red main\nmac=%s\n' "$MERGED_HEAD" "$mac" > "$M/.locks/go/take-back.77.$MERGED_HEAD"
}
tb_merge() {
    HANDOVER_DIR="$M" MOG_ANCHOR_SETUP=tb_anchor STUB_SHA="$MERGED_HEAD" STUB_JIRA_BUILD=1 STUB_PR_BODY="" \
        STUB_PR_TITLE='Revert "fix(x): [ACME-1] broken (#12)"' run_mog "$1" "$2" -- --go "$M/.locks/go/take-back.77.$MERGED_HEAD"
}
approve 'red main' || fail "approve (setup)"
tb_merge 0 "a proven take-back merges with no judge, ledger or remainder line"
assert_merge_has "the take-back pins its head" "--match-head-commit $MERGED_HEAD"
assert_merge_lacks "the take-back uses no administrator merge" "--admin"
assert_jira_log_has "the taken-back ticket is reopened" "transition ACME-1 To Do"
STUB_TB_REFUSE=1 tb_merge 17 "a head that is no longer the exact reverse does not merge"
no_merge_call "refused proof"
approve 'other words' || fail "approve (setup)"
tb_merge 17 "an approval not signed for this why line does not merge"
no_merge_call "edited approval"

echo "test-take-back: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
