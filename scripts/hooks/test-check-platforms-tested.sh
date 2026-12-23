#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-platforms-tested.sh.
#
# Builds a throwaway git repo with a main branch, a feature branch, and
# controlled commit messages, then runs the hook from inside it.
#
# Usage: bash scripts/hooks/test-check-platforms-tested.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOOK="$SCRIPT_DIR/check-platforms-tested.sh"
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

run_in() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        ( cd "$dir" && env "$env_assign" bash "$HOOK" >/dev/null 2>&1 )
    else
        ( cd "$dir" && bash "$HOOK" >/dev/null 2>&1 )
    fi
    echo "$?"
}

d=$(make_repo "scripts/foo.sh" "feat: add foo") || exit 1
assert_rc "sensitive .sh + no attestation"            1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "x.ps1" "feat: add ps1") || exit 1
assert_rc "sensitive .ps1 + no attestation"           1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/sub/foo.sh" "feat: nested sh") || exit 1
assert_rc "scripts/ nested + no attestation"          1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "src/foo.ts" "feat: ts only") || exit 1
assert_rc "non-sensitive file"                        0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "README.md" "docs: readme") || exit 1
assert_rc "docs only"                                 0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/telegram/README.md" "docs: telegram readme") || exit 1
assert_rc "scripts/ README.md only needs no attestation"  0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/notes.txt" "docs: notes") || exit 1
assert_rc "scripts/ .txt only needs no attestation"       0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/telegram/README.md scripts/foo.sh" "feat: foo and readme") || exit 1
assert_rc "scripts/ README.md + .sh + no attestation = block" 1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/telegram/README.md scripts/data.json" "feat: data") || exit 1
assert_rc "scripts/ README.md + non-doc file = block"     1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: linux, windows\n')") || exit 1
assert_rc "sensitive + attestation linux+windows"     0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: gitbash (msys2), wsl\n')") || exit 1
assert_rc "sensitive + attestation gitbash/wsl"       0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested:\n')") || exit 1
assert_rc "sensitive + empty attestation = block"     1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: yes\n')") || exit 1
assert_rc "sensitive + unrecognised value = block"    1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: none — could not try linux\n')") || exit 1
assert_rc "attestation with the token buried in prose = block" 1 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: windows-gitbash — ran the shell suites\n')") || exit 1
assert_rc "token first + trailing prose"              0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: linuxish\n')") || exit 1
assert_rc "token that is a prefix of a longer word = block" 1 "$(run_in "$d")"
rm -rf "$d"


d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\n[skip platforms-check]\n')") || exit 1
assert_rc "sensitive + skip marker"                   0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\n    [skip platforms-check]\n')") || exit 1
assert_rc "sensitive + INDENTED skip marker (BSD-grep safe)" 0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "feat: foo") || exit 1
assert_rc "sensitive + env bypass"                    0 "$(run_in "$d" "PLATFORMS_TESTED_OK=1")"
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
    mkdir -p scripts
    echo x > scripts/foo.sh
    git add -A
    {
        echo "feat: bulky earlier commit"
        echo
        awk 'BEGIN { for (i = 0; i < 4000; i++) print "padding line for pipe-buffer bulk" }'
    } > "$d/.bulkmsg"
    git -c commit.gpgsign=false commit -q -F "$d/.bulkmsg"
    rm -f "$d/.bulkmsg"
    echo y >> scripts/foo.sh
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: attested change

Platforms tested: linux, windows"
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
    echo "non-sensitive ts" > src.ts
    git add src.ts
    git -c commit.gpgsign=false commit -q -m "feat: non-sensitive change"
    git checkout -q main
    mkdir -p scripts
    echo "other change" > scripts/other.sh
    git add scripts/other.sh
    git -c commit.gpgsign=false commit -q -m "feat: other shell change on main"
    git push -q origin main >/dev/null 2>&1
    git reset -q --hard HEAD~1
    git checkout -q feat/x
    git fetch -q origin main >/dev/null 2>&1
) >/dev/null 2>&1 || exit 1
assert_rc "linked-worktree: feat non-sensitive, ignore origin-only sh" 0 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
rm -rf "$d" "$origin"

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
    mkdir -p scripts
    echo "my change" > scripts/mine.sh
    git add scripts/mine.sh
    git -c commit.gpgsign=false commit -q -m "feat: my shell change"
    git checkout -q main
    mkdir -p scripts
    echo "other" > scripts/other.sh
    git add scripts/other.sh
    git -c commit.gpgsign=false commit -q -m "feat: other shell change on main"
    git push -q origin main >/dev/null 2>&1
    git reset -q --hard HEAD~1
    git checkout -q feat/x
    git fetch -q origin main >/dev/null 2>&1
) >/dev/null 2>&1 || exit 1
assert_rc "linked-worktree: feat has sensitive sh, still blocks"      1 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
rm -rf "$d" "$origin"

d=$(make_repo "scripts/foo.sh" "feat: add foo") || exit 1
assert_rc "no-fetch + no origin -> fall back to local main"           1 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    mkdir -p scripts
    echo r > scripts/foo.sh
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: foo"
) >/dev/null 2>&1 || exit 1
assert_rc "on main branch — skip"                     0 "$(run_in "$d")"
rm -rf "$d"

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

d=$(make_master_repo "scripts/foo.sh" "feat: add foo") || exit 1
assert_rc "master-default: sensitive .sh + no attestation = block (base resolved to master)" 1 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
rm -rf "$d"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b master
    git config user.email t@t
    git config user.name t
    mkdir -p scripts
    echo r > scripts/foo.sh
    git add -A
    git -c commit.gpgsign=false commit -q -m "feat: foo"
) >/dev/null 2>&1 || exit 1
assert_rc "on master branch — skip"                   0 "$(run_in "$d")"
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

d=$(make_no_default_repo "scripts/foo.sh" "feat: add foo") || exit 1
assert_rc "unresolvable base, online -> fail CLOSED (exit 2)"         2 "$(run_in "$d")"
assert_rc "unresolvable base, NO_FETCH -> skip + warn (exit 0)"       0 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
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
    mkdir -p "${base}-wt/scripts"; echo 'echo hi' > "${base}-wt/scripts/new.sh"
    git -C "${base}-wt" add -A
    git -C "${base}-wt" -c commit.gpgsign=false commit -q -m "feat: shell, no attestation"
) >/dev/null 2>&1 || exit 1
wtgd="${base}/.git/worktrees/$(basename "${base}-wt")"
rc_wt=$( cd "${base}-wt" && env GIT_DIR="$wtgd" PLATFORMS_TESTED_NO_FETCH=1 bash "$HOOK" >/dev/null 2>&1; echo $? )
assert_rc "linked worktree (primary on main): reads worktree branch + blocks" 1 "$rc_wt"
git -C "$base" worktree remove --force "${base}-wt" >/dev/null 2>&1 || true
rm -rf "$origin" "$base" "${base}-wt"

d=$(fixture_mktemp_dir) || exit 1
(
    fixture_enter_git_init_dir "$d" || exit 1
    git init -q -b main
    git config user.email t@t
    git config user.name t
    echo r > README.md; git add -A; git -c commit.gpgsign=false commit -q -m init
    git checkout -q --orphan feat/x
    git rm -rfq . 2>/dev/null || true
    mkdir -p scripts; echo 'echo x' > scripts/foo.sh
    git add -A; git -c commit.gpgsign=false commit -q -m "feat: orphan sensitive"
) >/dev/null 2>&1 || exit 1
assert_rc "orphan branch (no merge base) -> fail CLOSED (exit 2)"    2 "$(run_in "$d" "PLATFORMS_TESTED_NO_FETCH=1")"
rm -rf "$d"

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
LAST_RC=""
run_out() {
    local dir="$1" env_assign="${2:-}"
    if [ -n "$env_assign" ]; then
        LAST_OUT=$( cd "$dir" && env "$env_assign" bash "${RUN_HOOK:-$HOOK}" 2>&1 )
    else
        LAST_OUT=$( cd "$dir" && bash "${RUN_HOOK:-$HOOK}" 2>&1 )
    fi
    LAST_RC=$?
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

d=$(make_repo2 "scripts/foo.sh" "feat: a" "$(printf 'feat: b\n\nPlatforms tested: linux\n')") || exit 1
assert_rc "trailer only in commit 2"                   0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "scripts/foo.sh" "feat: a" "$(printf 'feat: b\n\nPlatforms tested: Linux\n')") || exit 1
assert_rc "mixed-case trailer in commit 2"             0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "scripts/foo.sh" "$(printf 'feat: a\n\nPlatforms tested: yes\n')" "$(printf 'feat: b\n\nPlatforms tested: linux\n')") || exit 1
assert_rc "split verdict: yes first, linux later" 0 "$(run_in "$d")"
rm -rf "$d"
d=$(make_repo2 "scripts/foo.sh" "feat: a" "$(printf 'chore: attest\n\nPlatforms tested: linux\n')" empty) || exit 1
assert_rc "named fix: an empty follow-up commit"  0 "$(run_in "$d")"
rm -rf "$d"

d=$(make_merge_only_repo "scripts/foo.sh" "$(printf 'Merge side\n\nPlatforms tested: linux\n')") || exit 1
run_out "$d"
assert_rc "merge-only trailer = block"                 1 "$LAST_RC"
assert_has "merge-only trailer names case (c)" "present only in a merge commit" "$LAST_OUT"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "$(printf 'feat: foo\n\nPlatforms tested: linux\n')") || exit 1
nolib=$(fixture_mktemp_dir) || exit 1
mkdir -p "$nolib/scripts/hooks" "$nolib/scripts/guardrails"
cp "$HOOK" "$nolib/scripts/hooks/check-platforms-tested.sh"
cp "$SCRIPT_DIR/../guardrails/lib.sh" "$nolib/scripts/guardrails/lib.sh"
RUN_HOOK="$nolib/scripts/hooks/check-platforms-tested.sh" run_out "$d"
assert_rc "attest-trailers.sh missing = rc2 (cannot evaluate)" 2 "$LAST_RC"
assert_has "lib missing names the file" "cannot source scripts/lib/attest-trailers.sh" "$LAST_OUT"
rm -rf "$d" "$nolib"

d=$(make_repo "scripts/foo.sh" "feat: add foo") || exit 1
run_out "$d"
assert_rc "no attestation = block (refusal text)"      1 "$LAST_RC"
assert_has "refusal names the one fix" "one more ordinary (non-merge) commit" "$LAST_OUT"
assert_lacks "refusal does not say (or amend)" "(or amend)" "$LAST_OUT"
assert_lacks "refusal does not offer the PR description" "PR description" "$LAST_OUT"
assert_lacks "refusal does not mention the PR body" "PR body" "$LAST_OUT"
assert_lacks "refusal does not offer the env bypass" "PLATFORMS_TESTED_OK=1" "$LAST_OUT"
assert_lacks "refusal does not offer the skip marker" "[skip platforms-check]" "$LAST_OUT"
rm -rf "$d"

d=$(make_repo "scripts/foo.sh" "feat: foo no attestation") || exit 1
stub_dir=$(fixture_mktemp_dir) || exit 1
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "Platforms tested: linux"\n' > "$stub_dir/gh"
chmod +x "$stub_dir/gh"
rc=0; ( cd "$d" && PATH="$stub_dir:$PATH" bash "$HOOK" >/dev/null 2>&1 ) || rc=$?
assert_rc "code + PR-body Platforms tested via gh stub = block" 1 "$rc"
rm -rf "$d" "$stub_dir"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
