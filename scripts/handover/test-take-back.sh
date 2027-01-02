#!/usr/bin/env bash
# Promise: a merged PR is taken back without judge or recording only when the head is proven from Git to be its exact reverse and touches nothing covered.
# shellcheck disable=SC2016,SC2034
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"
export ARMAUTOMERGE=1 USER_SLUG=u

TB="$SCRIPT_DIR/take-back.sh"
T="$MOG_SUITE_TMP/take-back"
mkdir -p "$T/bin" "$T/root/.locks/go" || exit 1
export GH_READ_ENV_ROOT="$T"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
printf '#!/usr/bin/env bash\ncase "$1 $2" in\n "repo view") printf owner/repo ;;\n "pr view") cat "%s/view" ;;\n "api "*"/pulls") [ ! -f "%s/prev" ] || cat "%s/prev" ;;\n "api graphql") cat "%s/opened"; printf "%%s\\n" "$@" > "%s/graphql.args" ;;\n "api "*"/git/commits/"*) cat "%s/tree" ;;\n "api "*"/git/commits") printf "%%s\\n" "$@" > "%s/commit.args"; printf newsha ;;\n "api -X") printf "%%s\\n" "$@" > "%s/ref.args" ;;\n *) exit 91 ;;\nesac\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" "$T" > "$T/bin/gh"
chmod +x "$T/bin/gh"

g() { git -C "$W" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
put() { mkdir -p "$(dirname "$W/$1")" && printf '%s\n' "$2" > "$W/$1" && g add -A && g commit -qm "$3"; }
new_repo() {
    W="$T/$1"
    git init -q --bare -b main "$W.git" && git init -q -b main "$W" || return 1
    g remote add origin "$W.git" || return 1
    mkdir -p "$W/scripts/ci"
    printf '%s\n' '^\.github/' '^scripts/ci/' '^scripts/handover/merge-on-green\.sh$' '^scripts/handover/chief-kit/go\.sh$' > "$W/scripts/ci/ci-trust-paths.txt"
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
prove() { PATH="$T/bin:$PATH" TAKE_BACK_DIR="$W" bash "$TB" prove 12 "$HEAD_SHA" 2>&1 | sed '/^gh-read:/d'; }
says() {
    local out
    out=$(prove)
    case "$out" in $2*) pass ;; *) fail "$1 (got: $out)" ;; esac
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
refused_case plugin marketplace/plugins/p/skills/s.md plugin
refused_case codex .codex/codex-hook-adapter.sh protected
refused_case agents .agents/hooks.json protected
refused_case gohook core/internal/chain/chain.go protected
refused_case gophase scripts/himmel/phase-entry.sh protected
refused_case hermesguard scripts/hermes/assets/parity_guard.py protected
refused_case hermesprog scripts/hermes/egress-gate.sh protected
refused_case otherguard scripts/telegram/round-guard.ts protected
refused_case codexlauncher scripts/codex/codex-arg-filter.sh protected
refused_case vaultwiring templates/luna-second-brain/_profiles/salus/.claude/settings.json protected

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

refused_case guardrail scripts/guardrails/x.sh protected
refused_case oddname 'scripts/state/naïve.sql' protected

own_list_case() {
    new_repo "$1" || { fail "$1 (setup: repo)"; return 1; }
    cp "$SCRIPT_DIR/../ci/ci-trust-paths.txt" "$W/scripts/ci/ci-trust-paths.txt"
    if ! { g add -A && g commit -qm 'the real list'; }; then fail "$1 (setup: list)"; return 1; fi
    merge_of "$2" broken || { fail "$1 (setup: merge)"; return 1; }
    reversal || { fail "$1 (setup: reversal)"; return 1; }
    view
    says "$1" "REFUSED protected:"
}
own_list_case takebackprog scripts/handover/take-back.sh
own_list_case gatelib scripts/lib/go-gate.sh
own_list_case approvalprog scripts/handover/chief-kit/go.sh
own_list_case mergeprog scripts/handover/merge-on-green.sh
if bash "$SCRIPT_DIR/../lib/check-pr-title.sh" 'Revert "fix(x): [ACME-1] broken (#12)"' >/dev/null 2>&1; then pass; else fail "GitHub's revert title passes check-pr-title.sh"; fi

new_repo moved || fail "moved (setup: repo)"
mkdir -p "$W/scripts/hooks"
if ! { g mv app.txt scripts/hooks/app.sh && g commit -qm 'broken move'; }; then fail "moved (setup: move)"; fi
MERGE=$(g rev-parse HEAD)
reversal || fail "moved (setup: reversal)"
view
says "a move out of a protected directory is refused" "REFUSED protected:"

setup_case rebased app.txt
printf '12\n' > "$T/prev"
says "a merge of several commits is refused" "REFUSED not-squash:"
rm -f "$T/prev"

setup_case title app.txt
if ! { g checkout -q rev && g commit -q --amend -m 'Revert "another change (#99)"'; }; then fail "title (setup: commit)"; fi
HEAD_SHA=$(g rev-parse HEAD)
if ! { g checkout -q main && g push -qf origin rev; }; then fail "title (setup: push)"; fi
says "a title naming another merge does not change the proof" "ok $MERGE"
rm -f "$T/view"
says "a failed PR read refuses" "*take-back: cannot read PR"
view
g remote set-url origin "$T/absent.git"
says "a failed fetch of main refuses" "*take-back: cannot fetch"

setup_case opening app.txt
printf '34\trevhead\trevert-12\thttps://example.invalid/34\n' > "$T/opened"
printf 'treesha' > "$T/tree"
out=$(PATH="$T/bin:$PATH" TAKE_BACK_DIR="$W" bash "$TB" open 12 2>&1 | sed '/^gh-read:/d')
check_eq "open names the reversal and its new head" "$out" "opened #34 head newsha https://example.invalid/34"
msg=$(sed -n '/^message=/,/^tree=/p' "$T/commit.args" | sed '1s/^message=//; /^tree=/d')
if grep -qx 'tree=treesha' "$T/commit.args" && grep -qx 'parents\[\]=revhead' "$T/commit.args"; then pass; else fail "the added commit does not keep the tree on the reversal's head"; fi
printf '%s\n' "$msg" > "$T/msg"
if (cd "$W" && TICKET_ID_REQUIRED=1 JIRA_PROJECT_KEY=HIMMEL bash "$SCRIPT_DIR/../hooks/check-commit-msg.sh" "$T/msg" >/dev/null 2>&1); then pass; else fail "the added commit fails the commit rules"; fi
for kind in platforms security; do
    if (. "$SCRIPT_DIR/../lib/attest-trailers.sh" && attest_found "$kind" < "$T/msg"); then pass; else fail "the added commit lacks the $kind trailer"; fi
done
if grep -Eq '^Promise:[[:space:]]*[^[:space:]]+([[:space:]]+[^[:space:]]+){2,}' "$T/msg"; then pass; else fail "the added commit has no promise line"; fi
if grep -qx 'force=false' "$T/ref.args"; then pass; else fail "the branch is not moved without force"; fi
sed -n '/^body=/,/^query=/p' "$T/graphql.args" | sed '1s/^body=//; /^query=/d' > "$T/body"
if python3 -I "$SCRIPT_DIR/../lib/pr_user_summary.py" "$T/body" >/dev/null 2>&1; then pass; else fail "the body fails the user summary check"; fi

setup_case go app.txt
go_take() { (cd "$W" && PATH="$T/bin:$PATH" HIMMEL_REPO="$W" HANDOVER_DIR="$T/root" bash "$SCRIPT_DIR/chief-kit/go.sh" "$@" 2>"$T/go.err"); }
gate() { (. "$SCRIPT_DIR/../lib/go-gate.sh" && go_takeback_gate 77 "$HEAD_SHA" "$T/root" owner/repo); }
file="$T/root/.locks/go/take-back.77.$HEAD_SHA"
out=$(go_take --take-back 12 --why 'main is red, nothing builds on it' 77 "$HEAD_SHA")
check_eq "go.sh writes the take-back approval ($(cat "$T/go.err"))" "$out" "$file"
check_eq "the approval verifies and names the merged PR" "$(gate)" 12
sed -i.bak 's/^why=.*/why=other words/' "$file"
if gate >/dev/null; then fail "an edited why line still verifies"; else pass; fi
for field in pr head take-back; do
    sed "s/^$field=.*/$field=99/" "$file.bak" > "$file"
    if gate >/dev/null; then fail "an edited $field still verifies"; else pass; fi
done
cp "$file.bak" "$file"
if (. "$SCRIPT_DIR/../lib/go-gate.sh" && go_takeback_gate 77 "$HEAD_SHA" "$T/root" other/repo) >/dev/null; then fail "another repo verifies"; else pass; fi
if go_take --take-back 12 77 "$HEAD_SHA" >/dev/null; then fail "go.sh took a take-back with no why line"; else pass; fi
if HIMMEL_CONSOLE_LEG=1 go_take --take-back 12 --why x 77 "$HEAD_SHA" >/dev/null; then fail "a worker wrote a take-back approval"; else pass; fi

echo "test-take-back: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
