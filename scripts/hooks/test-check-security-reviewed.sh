#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-security-reviewed.sh.
#
# Builds a throwaway git repo with a main branch, a feature branch, and
# controlled commit messages, then runs the hook from inside it.
#
# Usage: bash scripts/hooks/test-check-security-reviewed.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/check-security-reviewed.sh"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/fixture-tempdir.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

make_repo() {
    local files="$1" msg="$2"
    local dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        echo r > README.md
        git add README.md
        git -c commit.gpgsign=false commit -q -m "init"
        git checkout -q -b feat/x
        # shellcheck disable=SC2086 # files is space-separated, intentional split
        for f in $files; do
            mkdir -p "$(dirname "$f")"
            echo "x" > "$f"
        done
        git add -A
        # shellcheck disable=SC2086 # files is space-separated
        git -c commit.gpgsign=false commit -q -m "$msg"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

empty_mktemp_caller=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$empty_mktemp_caller" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    echo safe > README.md
    git add README.md
    git -c commit.gpgsign=false commit -q -m "baseline"
) || exit 1
empty_mktemp_stub=$(fixture_mktemp_dir) || exit 1
cat > "$empty_mktemp_stub/mktemp" <<'STUB'
#!/usr/bin/env bash
printf '\n'
exit 0
STUB
chmod +x "$empty_mktemp_stub/mktemp"
empty_mktemp_before=$(git -C "$empty_mktemp_caller" rev-parse HEAD)
empty_mktemp_rc=0
(
    cd "$empty_mktemp_caller" || exit 99
    PATH="$empty_mktemp_stub:$PATH" make_repo "src/other.ts" "fixture must not commit"
) >/dev/null 2>&1 || empty_mktemp_rc=$?
empty_mktemp_after=$(git -C "$empty_mktemp_caller" rev-parse HEAD)
if [ "$empty_mktemp_rc" -ne 0 ] && [ "$empty_mktemp_before" = "$empty_mktemp_after" ] &&
        [ -z "$(git -C "$empty_mktemp_caller" status --porcelain)" ]; then
    echo "PASS empty mktemp fails closed without committing in cwd"
else
    echo "FAIL empty mktemp guard (rc=$empty_mktemp_rc before=$empty_mktemp_before after=$empty_mktemp_after)"
    FAILED=$((FAILED + 1))
fi
rm -rf "$empty_mktemp_caller" "$empty_mktemp_stub"

run_in() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        ( cd "$dir" && env "$env_assign" bash "$HOOK" >/dev/null 2>&1 )
    else
        ( cd "$dir" && bash "$HOOK" >/dev/null 2>&1 )
    fi
    echo "$?"
}

make_gh_stub() {
    local body="$1"
    local d
    d=$(fixture_mktemp_dir) || return 1
    cat > "$d/gh" <<STUB_EOF
#!/usr/bin/env bash
printf '%s\n' "$body"
STUB_EOF
    chmod +x "$d/gh"
    echo "$d"
}

run_in_with_path() {
    local dir="$1" stub_dir="$2"
    ( cd "$dir" && PATH="$stub_dir:$PATH" bash "$HOOK" >/dev/null 2>&1 )
    echo "$?"
}

LAST_MSG=""
LAST_RC=""
run_capture() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        LAST_MSG=$( cd "$dir" && env "$env_assign" bash "$HOOK" 2>&1 >/dev/null )
    else
        LAST_MSG=$( cd "$dir" && bash "$HOOK" 2>&1 >/dev/null )
    fi
    LAST_RC=$?
}

assert_msg_contains() {
    local label="$1" haystack="$2" needle="$3"
    if grep -qF -- <<<"$haystack" "$needle"; then
        echo "PASS $label"
    else
        echo "FAIL $label — message missing expected text: $needle"
        echo "     message was: $haystack"
        FAILED=$((FAILED + 1))
    fi
}

assert_msg_absent() {
    local label="$1" haystack="$2" needle="$3"
    if grep -qF -- <<<"$haystack" "$needle"; then
        echo "FAIL $label — message unexpectedly contains: $needle"
        echo "     message was: $haystack"
        FAILED=$((FAILED + 1))
    else
        echo "PASS $label"
    fi
}

d=$(make_repo "src/foo.ts" "feat: add foo") || exit 1
assert_rc "code change + no attestation"             1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "feat: add shell") || exit 1
assert_rc "scripts/ change + no attestation"         1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/api/handler.py" "feat: add handler") || exit 1
assert_rc "python code + no attestation"             1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "README.md" "docs: readme") || exit 1
assert_rc "docs-only (.md)"                          0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "docs/setup.md notes.txt" "docs: notes") || exit 1
assert_rc "docs/ + .txt only"                        0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "handovers/foo.md" "docs: handover") || exit 1
assert_rc "handovers/ only"                          0 "$(run_in "$d")"
rm -rf "$d"

for token in manual claude-code-security-review pr-review-toolkit ad-hoc; do
    d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: %s\n' "$token")") || exit 1
    assert_rc "code + attestation token='$token'"    0 "$(run_in "$d")"
    rm -rf "$d"
done

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manual.\n')") || exit 1
assert_rc "code + 'manual.' (period end-anchor)"     0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manual, fixed regex.\n')") || exit 1
assert_rc "code + 'manual, ...' (comma end-anchor)"  0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manualish\n')") || exit 1
assert_rc "code + 'manualish' substring = block"     1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: please-manual-do-it\n')") || exit 1
assert_rc "code + 'please-manual-do-it' = block"     1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: cat /etc/n/a.txt\n')") || exit 1
assert_rc "code + 'n/a' inside path = block (n/a token removed)" 1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: n/a\n')") || exit 1
assert_rc "code + 'n/a' alone = block (token removed)" 1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: yes\n')") || exit 1
assert_rc "code + unrecognised value = block"        1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed:\n')") || exit 1
assert_rc "code + empty value = block"               1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: after review, manual\n')") || exit 1
assert_rc "1681 prose-before-token = block"          1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: no manual review was performed\n')") || exit 1
assert_rc "1681 NEGATED attestation = block"         1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "$(printf 'PR body line.\nSecurity reviewed: after review, manual\n')") || exit 1
assert_rc "1681 PR-body prose-before-token = block"  1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "$(printf 'PR body line.\nSecurity reviewed: no manual review was performed\n')") || exit 1
assert_rc "1681 PR-body NEGATED attestation = block" 1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manual — read the diff for injection/secrets\n')") || exit 1
assert_rc "1681 'manual — <prose>' still passes"     0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manual; no new surface\n')") || exit 1
assert_rc "1681 'manual;' (semicolon end-anchor) passes" 0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\n  Security reviewed: manual\n')") || exit 1
assert_rc "1681 indented trailer still passes"       0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "feat: no attestation at all") || exit 1
run_capture "$d"; rc=$LAST_RC
assert_rc           "1562 case(a): no trailer -> block rc=1"            1 "$rc"
assert_msg_contains "1562 case(a): says attestation missing"            "$LAST_MSG" "no"
assert_msg_contains "1562 case(a): says 'attestation was found' wording" "$LAST_MSG" "attestation was found"
assert_msg_contains "1562 case(a): names accepted tokens"               "$LAST_MSG" "claude-code-security-review"
assert_msg_contains "1562 case(a): shows required shape"                "$LAST_MSG" "token first, prose after"
assert_msg_absent   "1562 case(a): NOT the nonconforming wording"       "$LAST_MSG" "NONE matched"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: round guard only ever refuses on a missing trailer\n')") || exit 1
offend_sha=$(git -C "$d" rev-parse --short HEAD)
run_capture "$d"; rc=$LAST_RC
assert_rc           "1562 case(b): prose trailer -> block rc=1"         1 "$rc"
assert_msg_contains "1562 case(b): says present-but-nonconforming"      "$LAST_MSG" "NONE matched"
assert_msg_contains "1562 case(b): quotes the offending line"           "$LAST_MSG" "round guard only ever refuses"
assert_msg_contains "1562 case(b): quotes the source sha"               "$LAST_MSG" "$offend_sha"
assert_msg_contains "1562 case(b): names accepted tokens"               "$LAST_MSG" "claude-code-security-review"
assert_msg_absent   "1562 case(b): NOT the missing-attestation wording" "$LAST_MSG" "attestation was found"
assert_msg_absent   "1562 case(b): pure prose -> NO near-miss hint"     "$LAST_MSG" "STARTS with an accepted token"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manually reviewed the diff\n')") || exit 1
run_capture "$d"; rc=$LAST_RC
assert_rc           "1562 case(b) near-miss: manually -> block rc=1"    1 "$rc"
assert_msg_contains "1562 near-miss: says present-but-nonconforming"    "$LAST_MSG" "NONE matched"
assert_msg_contains "1562 near-miss: quotes offending line"             "$LAST_MSG" "manually reviewed the diff"
assert_msg_contains "1562 near-miss: near-miss hint present"            "$LAST_MSG" "STARTS with an accepted token"
assert_msg_contains "1562 near-miss: names the token/anchor rule"        "$LAST_MSG" "manually"
assert_msg_contains "1562 near-miss: explains the end-anchor"           "$LAST_MSG" "end-of-line"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\n    [skip security-review]\n')") || exit 1
assert_rc "non-docs + INDENTED skip marker (BSD-grep safe)" 0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\n[skip security-review]\n')") || exit 1
assert_rc "code + skip marker"                       0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "feat: foo") || exit 1
assert_rc "code + env bypass"                        0 "$(run_in "$d" "SKIP_SECURITY_REVIEW=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    echo r > README.md
    git add README.md
    git -c commit.gpgsign=false commit -q -m "init"
    git checkout -q -b feat/x
    mkdir -p src
    echo x > src/foo.ts
    git add -A
    {
        echo "feat: bulky earlier commit"
        echo
        awk 'BEGIN { for (i = 0; i < 4000; i++) print "padding line for pipe-buffer bulk" }'
    } > "$d/.bulkmsg"
    git -c commit.gpgsign=false commit -q -F "$d/.bulkmsg"
    rm -f "$d/.bulkmsg"
    echo y >> src/foo.ts
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: attested change

Security reviewed: manual"
) >/dev/null 2>&1
fixture_rc=$?
if [ "$fixture_rc" -ne 0 ]; then
    echo "FAIL >64KB fixture setup failed (rc=$fixture_rc); cannot assert on a broken fixture"
    FAILED=$((FAILED + 1))
else
    range_bytes=$(git -C "$d" log --format=%B main..HEAD | wc -c)
    if [ "$((range_bytes))" -le 65536 ]; then
        echo "FAIL >64KB range collapsed to $((range_bytes)) bytes (<= 65536); SIGPIPE path NOT exercised"
        FAILED=$((FAILED + 1))
    else
        assert_rc ">64KB range, attestation in newest commit" 0 "$(run_in "$d")"
    fi
fi
rm -rf "$d"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "$(printf '## Summary\nSome PR description prose.\n\n## Security review\n\nSecurity reviewed: manual\n')") || exit 1
assert_rc "code + PR-body has 'manual' via gh stub = block"  1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "$(printf '## Summary\nSome PR description with no security attestation anywhere.\n')") || exit 1
assert_rc "code + PR-body has no token via gh stub = block" 1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "$(printf 'PR body line.\nSecurity reviewed: manualish\n')") || exit 1
assert_rc "code + PR-body substring-gaming via gh stub = block" 1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts" "feat: foo no attestation") || exit 1
stub=$(make_gh_stub "Inline prose: Security reviewed: manual. Inline continues.") || exit 1
assert_rc "code + PR-body inline-prose 'Security reviewed:' mid-line = block (anchor protected)" 1 "$(run_in_with_path "$d" "$stub")"
rm -rf "$d" "$stub"

d=$(make_repo "src/foo.ts README.md" "feat: mixed") || exit 1
assert_rc "mixed code+docs + no attestation = block" 1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts README.md" "$(printf 'feat: mixed\n\nSecurity reviewed: manual\n')") || exit 1
assert_rc "mixed code+docs + attestation"            0 "$(run_in "$d")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    mkdir -p src
    echo r > src/foo.ts
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: foo"
) >/dev/null 2>&1 || exit 1
assert_rc "on main branch — skip"                    0 "$(run_in "$d")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
origin=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$origin" || exit 1
    git init -q --bare -b main
) >/dev/null 2>&1 || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git clone -q "$origin" . >/dev/null 2>&1
    git config user.email t@t
    git config user.name t
    echo r > README.md
    git add README.md
    git -c commit.gpgsign=false commit -q -m "init"
    git push -q origin main >/dev/null 2>&1
    git checkout -q -b feat/x
    echo "docs body" > docs.md
    git add docs.md
    git -c commit.gpgsign=false commit -q -m "docs: add docs"
    git checkout -q main
    mkdir -p src
    echo "other code" > src/other.ts
    git add src/other.ts
    git -c commit.gpgsign=false commit -q -m "feat: other code on main"
    git push -q origin main >/dev/null 2>&1
    git reset -q --hard HEAD~1
    git checkout -q feat/x
    git fetch -q origin main >/dev/null 2>&1
) >/dev/null 2>&1 || exit 1
assert_rc "linked-worktree: docs-only feat, ignore origin-only code" 0 "$(run_in "$d" "SECURITY_REVIEW_NO_FETCH=1")"
rm -rf "$d" "$origin"

make_master_repo() {
    local files="$1" msg="$2" dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b master
        git config user.email t@t
        git config user.name t
        echo r > README.md
        git add README.md
        git -c commit.gpgsign=false commit -q -m "init"
        git checkout -q -b feat/x
        # shellcheck disable=SC2086 # files is space-separated, intentional split
        for f in $files; do
            mkdir -p "$(dirname "$f")"
            echo "x" > "$f"
        done
        git add -A
        git -c commit.gpgsign=false commit -q -m "$msg"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

d=$(make_master_repo "src/foo.ts" "feat: add foo") || exit 1
assert_rc "master-default: code + no attestation = block (base resolved to master)" 1 "$(run_in "$d" "SECURITY_REVIEW_NO_FETCH=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b master
    git config user.email t@t
    git config user.name t
    mkdir -p src
    echo r > src/foo.ts
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: foo"
) >/dev/null 2>&1 || exit 1
assert_rc "on master branch — skip"                  0 "$(run_in "$d")"
rm -rf "$d"

make_no_default_repo() {
    local files="$1" msg="$2" dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b feat/x
        git config user.email t@t
        git config user.name t
        # shellcheck disable=SC2086 # files is space-separated, intentional split
        for f in $files; do mkdir -p "$(dirname "$f")"; echo x > "$f"; done
        git add -A
        git -c commit.gpgsign=false commit -q -m "$msg"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}

d=$(make_no_default_repo "src/foo.ts" "feat: add foo") || exit 1
assert_rc "unresolvable base, online -> fail CLOSED (exit 2)"         2 "$(run_in "$d")"
assert_rc "unresolvable base, NO_FETCH -> skip + warn (exit 0)"       0 "$(run_in "$d" "SECURITY_REVIEW_NO_FETCH=1")"
rm -rf "$d"

ngd=$(fixture_mktemp_dir) || exit 1
assert_rc "non-git dir -> rc=2 fail-closed (cannot read branch)"     2 "$(run_in "$ngd")"
rm -rf "$ngd"

origin=$(fixture_mktemp_dir) || exit 1; base=$(fixture_mktemp_dir) || exit 1
( fixture_enter_git_init_dir "$origin" || exit 1; git init -q --bare -b main ) >/dev/null 2>&1 || exit 1
(
    fixture_enter_git_init_dir "$base" || exit 1
    git clone -q "$origin" . >/dev/null 2>&1
    git config user.email t@t
    git config user.name t
    echo r > README.md; git add -A; git -c commit.gpgsign=false commit -q -m init
    git push -q origin main >/dev/null 2>&1
    git worktree add -q -b feat/x "${base}-wt" >/dev/null 2>&1
    mkdir -p "${base}-wt/src"; echo 'export const x = 1' > "${base}-wt/src/new.ts"
    git -C "${base}-wt" add -A
    git -C "${base}-wt" -c commit.gpgsign=false commit -q -m "feat: code, no attestation"
) >/dev/null 2>&1 || exit 1
wtgd="${base}/.git/worktrees/$(basename "${base}-wt")"
rc_wt=$( cd "${base}-wt" && env GIT_DIR="$wtgd" SECURITY_REVIEW_NO_FETCH=1 bash "$HOOK" >/dev/null 2>&1; echo $? )
assert_rc "linked worktree (primary on main): reads worktree branch + blocks" 1 "$rc_wt"
git -C "$base" worktree remove --force "${base}-wt" >/dev/null 2>&1 || true
rm -rf "$origin" "$base" "${base}-wt"

d=$(make_repo "src/foo.ts" "feat: code, no attestation") || exit 1
assert_rc "NO_FETCH with a resolvable base still gates (block rc=1)"  1 "$(run_in "$d" "SECURITY_REVIEW_NO_FETCH=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    echo r > README.md; git add -A; git -c commit.gpgsign=false commit -q -m init
    git checkout -q --orphan feat/x
    git rm -rfq . 2>/dev/null || true
    mkdir -p src; echo 'export const x = 1' > src/foo.ts
    git add -A; git -c commit.gpgsign=false commit -q -m "feat: orphan code"
) >/dev/null 2>&1 || exit 1
assert_rc "orphan branch (no merge base) -> fail CLOSED (exit 2)"    2 "$(run_in "$d" "SECURITY_REVIEW_NO_FETCH=1")"
rm -rf "$d"

BAD='Security reviewed: outbound write is one PR comment'
GOOD='Security reviewed: ad-hoc — reason'
make_repo2() {
    local files="$1" msg1="$2" msg2="$3" empty="${4:-}" dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        echo r > README.md
        git add README.md
        git -c commit.gpgsign=false commit -q -m "init"
        git checkout -q -b feat/x
        # shellcheck disable=SC2086 # files is space-separated, intentional split
        for f in $files; do
            mkdir -p "$(dirname "$f")"
            echo "x" > "$f"
        done
        git add -A
        git -c commit.gpgsign=false commit -q -m "$msg1"
        if [ -n "$empty" ]; then
            git -c commit.gpgsign=false commit -q --allow-empty -m "$msg2"
        else
            # shellcheck disable=SC2086 # files is space-separated
            set -- $files
            echo y >> "$1"
            git add -A
            git -c commit.gpgsign=false commit -q -m "$msg2"
        fi
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}
make_merge_only_repo() {
    local files="$1" msg="$2" dir
    dir=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$dir" || exit 1
        git init -q -b main
        git config user.email t@t
        git config user.name t
        echo r > README.md
        git add README.md
        git -c commit.gpgsign=false commit -q -m "init"
        git checkout -q -b feat/x
        # shellcheck disable=SC2086 # files is space-separated, intentional split
        for f in $files; do
            mkdir -p "$(dirname "$f")"
            echo "x" > "$f"
        done
        git add -A
        git -c commit.gpgsign=false commit -q -m "feat: no trailer"
        git checkout -q -b side main
        echo s > side.txt
        git add side.txt
        git -c commit.gpgsign=false commit -q -m "chore: side"
        git checkout -q feat/x
        git -c commit.gpgsign=false merge -q --no-ff side -m "$msg"
    ) || { rm -rf "$dir"; return 1; }
    echo "$dir"
}
LAST_OUT=""
LAST_RC2=""
run_out() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        LAST_OUT=$( cd "$dir" && env "$env_assign" bash "${RUN_HOOK:-$HOOK}" 2>&1 )
    else
        LAST_OUT=$( cd "$dir" && bash "${RUN_HOOK:-$HOOK}" 2>&1 )
    fi
    LAST_RC2=$?
}
assert_has() {
    case "$3" in
        *"$2"*) echo "PASS $1" ;;
        *) echo "FAIL $1 — output lacks [$2]"; FAILED=$((FAILED + 1)) ;;
    esac
}
assert_lacks() {
    case "$3" in
        *"$2"*) echo "FAIL $1 — output holds [$2]"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $1" ;;
    esac
}

d=$(make_repo2 "src/foo.ts" "feat: a" "$(printf 'feat: b\n\nSecurity reviewed: manual\n')") || exit 1
assert_rc "trailer only in commit 2"                   0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "src/foo.ts" "feat: a" "$(printf 'feat: b\n\nSecurity reviewed: Manual — x\n')") || exit 1
assert_rc "mixed-case trailer in commit 2"             0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "src/foo.ts" "$(printf 'feat: a\n\n%s\n' "$BAD")" "$(printf 'feat: b\n\n%s\n' "$GOOD")") || exit 1
assert_rc "split verdict: bad token first, good later" 0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "src/foo.ts" "feat: a" "$(printf 'chore: attest\n\n%s\n' "$GOOD")" empty) || exit 1
assert_rc "named fix: an empty follow-up commit"  0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo "src/foo.ts" "$(printf 'feat: a\n\n%s\n' "$BAD")") || exit 1
assert_rc "malformed-only security line = block"  1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_merge_only_repo "src/foo.ts" "$(printf 'Merge side\n\n%s\n' "$GOOD")") || exit 1
run_out "$d"
assert_rc "merge-only trailer = block"                 1 "$LAST_RC2"
assert_has "merge-only trailer names case (c)" "present only in a merge commit" "$LAST_OUT"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "$(printf 'feat: foo\n\nSecurity reviewed: manual\n')") || exit 1
nolib=$(fixture_mktemp_dir) || exit 1
mkdir -p "$nolib/scripts/hooks" "$nolib/scripts/guardrails"
cp "$HOOK" "$nolib/scripts/hooks/check-security-reviewed.sh"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$nolib/scripts/guardrails/lib.sh"
RUN_HOOK="$nolib/scripts/hooks/check-security-reviewed.sh" run_out "$d"
assert_rc "attest-trailers.sh missing = rc2 (cannot evaluate)" 2 "$LAST_RC2"
assert_has "lib missing names the file" "cannot source scripts/lib/attest-trailers.sh" "$LAST_OUT"
rm -rf "$d" "$nolib"

d=$(make_repo "src/foo.ts" "feat: add foo") || exit 1
run_out "$d"
assert_rc "no attestation = block (refusal text)"      1 "$LAST_RC2"
assert_has "refusal names the one fix" "one more ordinary (non-merge) commit" "$LAST_OUT"
assert_lacks "refusal does not say (or amend)" "(or amend)" "$LAST_OUT"
assert_lacks "refusal does not offer the PR description" "PR description" "$LAST_OUT"
assert_lacks "refusal does not mention the PR body" "PR body" "$LAST_OUT"
assert_lacks "refusal does not offer the env bypass" "SKIP_SECURITY_REVIEW=1" "$LAST_OUT"
assert_lacks "refusal does not offer the skip marker" "[skip security-review]" "$LAST_OUT"
rm -rf "$d"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
