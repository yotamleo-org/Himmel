#!/usr/bin/env bash
# Tests for the forge-dispatch seam: forge_detect across every
# remote-URL shape + verb routing to each backend via the GH_CMD
# stub seam.
# shellcheck disable=SC2119
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/forge.sh
# shellcheck disable=SC1091  # sourced at runtime; checked standalone by pre-commit
. "$SCRIPT_DIR/forge.sh"

PASS=0
FAIL=0
TMP_ROOT=""
# shellcheck disable=SC2329,SC2317  # invoked via the EXIT trap
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected='$2' actual='$3'"; fi
}

TMP_ROOT=$(mktemp -d)

export CR_APP=0
export CR_TRIGGER_REPOS="acme/widget"
export CR_TRIGGER_LEDGER_PATH="$TMP_ROOT/cr-triggered-heads"

echo "TEST: forge_detect honors FORGE override"
assert_eq "FORGE=github"    "github"    "$(FORGE=github forge_detect)"
rc=0; FORGE=gitlab forge_detect >/dev/null 2>&1 || rc=$?
assert_eq "FORGE=bogus → rc 2" "2" "$rc"

echo "TEST: forge_detect parses origin URL shapes"
REPO="$TMP_ROOT/repo"
git init -q "$REPO"
git -C "$REPO" remote add origin "https://github.com/owner/repo.git"

detect_for() {
    git -C "$REPO" remote set-url origin "$1"
    ( cd "$REPO" && forge_detect 2>/dev/null )
}
assert_eq "github https .git"  "github"    "$(detect_for 'https://github.com/owner/repo.git')"
assert_eq "github https"       "github"    "$(detect_for 'https://github.com/owner/repo')"
assert_eq "github ssh"         "github"    "$(detect_for 'git@github.com:owner/repo.git')"
assert_eq "uppercase host"     "github"    "$(detect_for 'https://GitHub.com/owner/repo')"

echo "TEST: forge_detect anchors on the host (fixtures/forge-origins.tsv)"
origins_tsv="$SCRIPT_DIR/fixtures/forge-origins.tsv"
n_origins=0
while IFS=$'\t' read -r want url; do
    case "$want" in ''|'#'*) continue ;; esac
    got=$(detect_for "$url"); [ -n "$got" ] || got=none
    assert_eq "origin $url" "$want" "$got"
    n_origins=$((n_origins+1))
done < "$origins_tsv"
if [ "$n_origins" -ge 30 ]; then pass "origin table was read ($n_origins cases)"; else fail "origin table was read" "only $n_origins cases from $origins_tsv"; fi

echo "TEST: forge_detect fails loud on unknown / missing origin"
git -C "$REPO" remote set-url origin "https://gitlab.com/owner/repo.git"
rc=0; ( cd "$REPO" && forge_detect ) >/dev/null 2>&1 || rc=$?
assert_eq "unknown host → rc 3" "3" "$rc"
NOREMOTE="$TMP_ROOT/noremote"; git init -q "$NOREMOTE"
rc=0; ( cd "$NOREMOTE" && forge_detect ) >/dev/null 2>&1 || rc=$?
assert_eq "no origin → rc 3" "3" "$rc"

echo "TEST: github verbs route through GH_CMD"
GH_STUB="$TMP_ROOT/gh-stub.sh"
cat >"$GH_STUB" <<'STUB'
#!/usr/bin/env bash
case "$* " in
    "auth status"*)        exit 0 ;;
    *"repo view"*nameWithOwner*) echo "owner/repo" ;;
    *"repo view"*defaultBranchRef*) echo "main" ;;
    *"api user"*)          echo "ghlogin" ;;
    *"pr list"*merged*)    echo "2" ;;
    *"pr list"*)           echo "7" ;;
    *"pr create"*)         echo "https://github.com/owner/repo/pull/9" ;;
    *"pr merge"*)          exit 0 ;;
    *"issue create"*)      echo "https://github.com/owner/repo/issues/5" ;;
    *) echo "stub: unhandled gh args: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$GH_STUB"

assert_eq "gh auth_status rc0"  "0" "$(FORGE=github GH_CMD="$GH_STUB" forge_auth_status; echo $?)"
assert_eq "gh repo_nwo"         "owner/repo" "$(FORGE=github GH_CMD="$GH_STUB" forge_repo_nwo)"
assert_eq "gh default_branch"   "main" "$(FORGE=github GH_CMD="$GH_STUB" forge_default_branch)"
assert_eq "gh user_slug"        "ghlogin" "$(FORGE=github GH_CMD="$GH_STUB" forge_user_slug)"
assert_eq "gh pr_find_open"     "7" "$(FORGE=github GH_CMD="$GH_STUB" forge_pr_find_open feat/x)"
assert_eq "gh pr_create url"    "https://github.com/owner/repo/pull/9" "$(FORGE=github GH_CMD="$GH_STUB" forge_pr_create T B main feat/x)"
assert_eq "gh pr_has_merged"    "2" "$(FORGE=github GH_CMD="$GH_STUB" forge_pr_has_merged feat/x)"
assert_eq "gh issue_create url" "https://github.com/owner/repo/issues/5" "$(FORGE=github GH_CMD="$GH_STUB" forge_issue_create owner/repo "A nit" "Fix it." cr-deferred)"

echo "TEST: github pr_mergeable computes conflicts locally (git merge-tree)"
MREPO="$TMP_ROOT/mergerepo"
git init -q -b main "$MREPO" 2>/dev/null || { git init -q "$MREPO"; git -C "$MREPO" checkout -q -b main; }
git -C "$MREPO" config user.email t@t.t
git -C "$MREPO" config user.name test
printf 'a\nb\nc\n' > "$MREPO/f"; git -C "$MREPO" add f; git -C "$MREPO" commit -qm base
git -C "$MREPO" checkout -q -b feat/clean
echo x > "$MREPO/g"; git -C "$MREPO" add g; git -C "$MREPO" commit -qm clean
git -C "$MREPO" checkout -q -b feat/conflict main
printf 'a\nTHEIRS\nc\n' > "$MREPO/f"; git -C "$MREPO" add f; git -C "$MREPO" commit -qm theirs
git -C "$MREPO" checkout -q main
printf 'a\nOURS\nc\n' > "$MREPO/f"; git -C "$MREPO" add f; git -C "$MREPO" commit -qm ours
CLEAN_OID=$(git -C "$MREPO" rev-parse feat/clean)
CONFLICT_OID=$(git -C "$MREPO" rev-parse feat/conflict)

MT_STUB="$TMP_ROOT/gh-mergetree.sh"
cat >"$MT_STUB" <<'STUB'
#!/usr/bin/env bash
case "$* " in
    *"pr view"*baseRefName*)
        [ "${MT_NOPR:-0}" = "1" ] && exit 1
        printf '%s %s\n' "${MT_BASE:-main}" "${MT_HEAD:?MT_HEAD unset}"
        ;;
    *) echo "stub: unhandled gh args: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$MT_STUB"

assert_eq "gh pr_mergeable MERGEABLE (clean branch)" "MERGEABLE" \
    "$(cd "$MREPO" && FORGE=github GH_CMD="$MT_STUB" MT_HEAD="$CLEAN_OID" forge_pr_mergeable feat/clean)"
assert_eq "gh pr_mergeable CONFLICTING (real overlap)" "CONFLICTING" \
    "$(cd "$MREPO" && FORGE=github GH_CMD="$MT_STUB" MT_HEAD="$CONFLICT_OID" forge_pr_mergeable feat/conflict)"
assert_eq "gh pr_mergeable no-PR → empty" "" \
    "$(cd "$MREPO" && FORGE=github GH_CMD="$MT_STUB" MT_NOPR=1 forge_pr_mergeable feat/x)"
assert_eq "gh pr_mergeable unresolvable head → UNKNOWN" "UNKNOWN" \
    "$(cd "$MREPO" && FORGE=github GH_CMD="$MT_STUB" MT_HEAD=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef forge_pr_mergeable feat/x)"
assert_eq "gh pr_mergeable gh-error → empty" "" \
    "$(cd "$MREPO" && FORGE=github GH_CMD=/no/such/gh forge_pr_mergeable feat/x)"

echo "TEST: github seam triggers CodeRabbit once per head SHA"
TRIG_LOG="$TMP_ROOT/trigger-comments.log"
: > "$TRIG_LOG"
export TRIG_LOG
TRIG_STUB="$TMP_ROOT/gh-trigger.sh"
cat >"$TRIG_STUB" <<'STUB'
#!/usr/bin/env bash
# `pr view` answers the seam's number/head/url lookup ($TRIG_HEAD selects the
# head); `pr comment` appends the posted body to $TRIG_LOG instead of posting.
case "${1:-} ${2:-}" in
    "pr create") echo "https://github.com/acme/widget/pull/42" ;;
    "pr view")   printf '%s %s %s\n' 42 "${TRIG_HEAD:?TRIG_HEAD unset}" "https://github.com/acme/widget/pull/42" ;;
    "pr comment")
        body=""
        while [ "$#" -gt 0 ]; do
            case "$1" in --body) body="${2:-}"; shift ;; esac
            shift
        done
        printf '%s\n' "$body" >> "${TRIG_LOG:?}"
        ;;
esac
exit 0
STUB
chmod +x "$TRIG_STUB"
trig_count() { wc -l < "$TRIG_LOG" 2>/dev/null | tr -d ' '; }

FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 TRIG_HEAD=sha-aaa forge_pr_create T B main feat/x >/dev/null 2>&1
assert_eq "seam-opened PR posts one trigger" "1" "$(trig_count)"
if grep -qx '@coderabbitai review' "$TRIG_LOG"; then
    pass "the posted body is '@coderabbitai review'"
else
    fail "trigger body" "got: $(cat "$TRIG_LOG")"
fi
if grep -qxF "acme/widget 42 sha-aaa" "$CR_TRIGGER_LEDGER_PATH"; then
    pass "the head is recorded in the shared ledger (repo PR sha)"
else
    fail "ledger record" "got: $(cat "$CR_TRIGGER_LEDGER_PATH" 2>/dev/null)"
fi

FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 TRIG_HEAD=sha-aaa forge_pr_create T B main feat/x >/dev/null 2>&1
assert_eq "a second call at the SAME head posts nothing" "1" "$(trig_count)"

FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 TRIG_HEAD=sha-bbb forge_pr_create T B main feat/x >/dev/null 2>&1
assert_eq "a NEW head posts again" "2" "$(trig_count)"

FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 TRIG_HEAD=sha-ccc forge_pr_set_body 42 T B >/dev/null 2>&1
assert_eq "pr_set_body at a new head triggers (script-advanced PR)" "3" "$(trig_count)"

FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 CR_PROFILE=none TRIG_HEAD=sha-ddd forge_pr_create T B main feat/x >/dev/null 2>&1
assert_eq "CR_PROFILE=none posts nothing" "3" "$(trig_count)"
FORGE=github GH_CMD="$TRIG_STUB" CR_APP=0 TRIG_HEAD=sha-eee forge_pr_create T B main feat/x >/dev/null 2>&1
assert_eq "an unarmed repo posts nothing" "3" "$(trig_count)"

assert_eq "pr_create stdout is still just the URL" "https://github.com/acme/widget/pull/42" \
    "$(FORGE=github GH_CMD="$TRIG_STUB" CR_APP=1 TRIG_HEAD=sha-fff forge_pr_create T B main feat/x 2>/dev/null)"

echo "TEST: a project still set to Bitbucket is found as if nothing were set, and its address is not shown"
git -C "$REPO" remote set-url origin https://user:tok@bitbucket.org/ws/repo.git
assert_eq "FORGE=bitbucket, bitbucket.org origin" \
    "forge_detect: origin (bitbucket.org) is not on github.com — set FORGE=github|local-git|none rc=3" \
    "$(cd "$REPO" && { FORGE=bitbucket forge_detect 2>&1 | tr '\n' ' '; printf 'rc=%s' "${PIPESTATUS[0]}"; })"

echo "TEST: FORGE=local-git derives the change id from the branch"
LG_REPO="$TMP_ROOT/lg-repo"
git init -q -b main "$LG_REPO"
git -C "$LG_REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$LG_REPO" checkout -q -b feat/x
assert_eq "local-git change id for feat/x" "br-feat-x" \
    "$(cd "$LG_REPO" && FORGE=local-git forge_change_id feat/x 2>&1)"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1
exit 0
