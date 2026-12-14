#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-cr-marker-on-pr-create.sh.
#
# the hook used to resolve the branch from CLAUDE_PROJECT_DIR
# (the main checkout, on `main`), but `gh pr create` actually runs in a
# worktree on a feature branch. It looked up cr-pending/main (empty) and
# never fired. The fix parses `--head <branch>` from the extracted
# `gh pr create` command and checks cr-pending/<that-branch> instead — and,
# because project_dir HEAD is main's HEAD (wrong for the head branch),
# BLOCKS on mere marker presence when resolved from --head.
#
# Covers (acceptance):
#   1. gh pr create --head feat/X (marker present for feat/X) -> BLOCK (exit 2),
#      with CLAUDE_PROJECT_DIR on main.
#   2. --head=feat/X form, marker present -> BLOCK (exit 2).
#   2b. -H feat/X short form, marker present -> BLOCK (exit 2).
#   2c. --head owner:feat/X fork form (owner stripped), marker present -> BLOCK.
#   3. --head feat/X, NO marker -> allow (exit 0).
#   4. No --head, marker present on current (project_dir) branch + SHA match
#      -> BLOCK (exit 2) — fall-back path not regressed.
#   5. Non-`gh pr create` command -> allow (exit 0).
#
# Matcher portability additionally covers:
#   6. `gh  pr   create` (extra whitespace) still matches -> BLOCK.
#   7. the matcher regex uses POSIX EREs only — no `\s`/`\b` (GNU-only, inert
#      on BSD grep, which would silently un-gate the whole hook on macOS).
#   8. the negative cases stay negative: a string literal, a comment, `ghx`,
#      and `gh pr created` must NOT match.
#   9. an argument-less invocation whose token-end char is a metacharacter
#      (`gh pr create;`, `$(gh pr create)`, `>`, `&&`) still matches -> BLOCK.
#
# Ordinary command positions additionally cover:
#  10. `{ … ; }`, `if`, `!`, a leading reserved word, and the wrapper commands
#      (`sudo`/`env`/`timeout`/`xargs`) all still reach the gate -> BLOCK.
#  11. the widening did NOT become "match anywhere": a grep search and a commit
#      message that merely QUOTE `gh pr create` stay negative -> allow.
#  12. the PreToolUse and PostToolUse matcher lines are byte-identical
#      (lockstep — they have already diverged once).
#
# The gate follows the TOOL CALL's repo, not CLAUDE_PROJECT_DIR; this
# additionally covers:
#  13. payload cwd = a foreign repo with a marker -> BLOCK (that repo's marker,
#      which CLAUDE_PROJECT_DIR could never see);
#      payload cwd = a foreign repo WITHOUT a marker while the himmel checkout
#      holds one for the SAME branch name -> allow (no cross-repo false block);
#      no cwd / a non-work-tree cwd -> unchanged CLAUDE_PROJECT_DIR fall-back;
#      `.tool_input.cwd` wins over `.cwd`;
#      a non-work-tree `.tool_input.cwd` does not shadow a valid `.cwd`, on the
#      jq path AND on the jq-less fallback;
#      cwd = a himmel WORKTREE with a marker, CLAUDE_PROJECT_DIR = the primary
#      on `main`, no --head -> BLOCK. That last one is a deliberate TIGHTENING
#      of a previously-missed block (spec §2.4) — pinned here so it is visible
#      in the suite rather than discovered in a live session.
#  14. `--repo <nwo>` divergence emits an ADVISORY but does NOT skip the gate:
#      `--repo` names the PR's TARGET repo, which for the fork/upstream flow is
#      deliberately not the local one, while the marker always belongs to the
#      repo the branch lives in. Exiting 0 there would un-gate every upstream
#      contribution — the very scenario this ticket exists for (CR codex-1).
#      The marker, not `--repo`, decides the exit code.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/check-cr-marker-on-pr-create.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMP_ROOT=$(mktemp -d)
if command -v cygpath >/dev/null 2>&1; then
    TMP_ROOT=$(cygpath -m "$TMP_ROOT")
fi
REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || {
    git init -q "$REPO"
    git -C "$REPO" symbolic-ref HEAD refs/heads/main || true
}
git -C "$REPO" -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m "init"
git -C "$REPO" branch -m main 2>/dev/null || true

git -C "$REPO" branch feat/X
WORKTREE="$TMP_ROOT/wt-featX"
git -C "$REPO" worktree add -q "$WORKTREE" feat/X

PROJECT_DIR="$REPO"

git_common=$(git -C "$REPO" rev-parse --git-common-dir)
case "$git_common" in
    /*|?:/*|?:\\*) ;;
    *)             git_common="$REPO/$git_common" ;;
esac
marker_for() { echo "${git_common}/cr-pending/$1"; }

write_marker() {
    local branch="$1"
    local m
    m=$(marker_for "$branch")
    mkdir -p "$(dirname "$m")"
    printf '%s | %s\n' "2026-05-31T00:00:00+00:00" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" > "$m"
}

run_hook() {
    local command_json="$1" sess_cwd="${2:-}" tool_cwd="${3:-}" proj="${4:-$PROJECT_DIR}"
    local ti payload
    ti="\"command\":\"$command_json\""
    if [ -n "$tool_cwd" ]; then ti="$ti,\"cwd\":\"$tool_cwd\""; fi
    payload="{\"tool_name\":\"Bash\",\"tool_input\":{$ti}"
    if [ -n "$sess_cwd" ]; then payload="$payload,\"cwd\":\"$sess_cwd\""; fi
    payload="$payload}"
    rc=0
    out=$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$proj" bash "$HOOK" 2>&1) || rc=$?
}

echo "TEST: gh pr create --head feat/X, marker present, project_dir on main -> BLOCK"
write_marker "feat/X"
run_hook "gh pr create --head feat/X --base main --title t --body b"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) on --head feat/X with marker"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi
case "$out" in
    *"Automated review pending for feat/X"*) pass "stderr names the head branch feat/X" ;;
    *) fail "expected 'Automated review pending for feat/X' in stderr" "out: $out" ;;
esac

printf -v padding '%262144s' ''
run_hook "gh pr create --head feat/X\\n#$padding"
if [ "$rc" -eq 2 ] && [[ "$out" == *"Automated review pending for feat/X"* ]]; then
    pass "a command larger than a pipe buffer still checks the pending marker"
else
    fail "large PR command with pending marker returned $rc" "$out"
fi

echo "TEST: --head=feat/X (equals form), marker present -> BLOCK"
run_hook "gh pr create --head=feat/X --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) on --head=feat/X with marker"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi

echo "TEST: -H feat/X (short form), marker present -> BLOCK"
run_hook "gh pr create -H feat/X --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) on -H feat/X with marker"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi

run_hook "gh pr create --head feat/notes --title documentation --body 'The example uses --head feat/X for its source.'"
if [ "$rc" -eq 0 ]; then
    pass "a branch mentioned in quoted documentation cannot select another branch's pending marker"
else
    fail "expected the marker check to use the PR source branch, got rc=$rc" "$out"
fi

# Test 2c: --head owner:feat/X (fork form), marker present -> BLOCK --
# The owner: segment must be stripped so the marker for the bare branch
# name is found.
echo "TEST: --head owner:feat/X (fork form), marker present -> BLOCK"
run_hook "gh pr create --head somefork:feat/X --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) on --head owner:feat/X (owner stripped)"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi
case "$out" in
    *"Automated review pending for feat/X"*) pass "stderr names bare branch feat/X (owner stripped)" ;;
    *) fail "expected 'Automated review pending for feat/X' in stderr" "out: $out" ;;
esac

for spelling in "-dH feat/X" "-dHfeat/X" "-dH=feat/X" "-H=feat/X" "-Hfeat/X" "-Hsomefork:feat/X"; do
    echo "TEST: gh pr create $spelling, marker present -> BLOCK"
    run_hook "gh pr create $spelling --base main"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2) on $spelling with marker"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done

write_marker "feat/X"
for spelling in "--title fix -Hfoo" "--title fix -SHA" "--title fix -HEAD" "--title fix -Hotfix" "--title fix ; grep -nH pat f"; do
    echo "TEST: gh pr create $spelling, marker on the cwd branch -> BLOCK"
    run_hook "gh pr create $spelling --base main" "$WORKTREE"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2) on $spelling"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done

echo "TEST: -Hother (no marker), cwd on main with no marker -> allow"
run_hook "gh pr create -Hother --base main"
if [ "$rc" -eq 0 ]; then
    pass "allowed (exit 0): unmarked short head, unmarked cwd branch"
else
    fail "expected exit 0, got rc=$rc" "out: $out"
fi

echo "TEST: --head feat/X -tHotfix, marker present -> BLOCK (H in -t value ignored)"
run_hook "gh pr create --head feat/X -tHotfix --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2): -tHotfix did not replace the head"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi

for spelling in "--title \\\"x -Hfoo\\\"" "--title \\\"-Hotfix release\\\"" "--body \\\"see -Hfoo\\\"" "-t -Hfoo" "--title \\\"diff against -HEAD~1\\\""; do
    echo "TEST: --head feat/X $spelling, cwd on unmarked main -> BLOCK"
    run_hook "gh pr create --head feat/X --base main $spelling"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2): $spelling did not replace the head"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done

for spelling in "-H feat/X --base main --title \\\"x -Hfoo\\\"" "-H feat/X --base main -t -Hfoo" "-H feat/X --base main --body \\\"see -Hfoo\\\"" "-H feat/X --base main --title \\\"diff against -HEAD~1\\\"" "--head other -H feat/X --base main --title \\\"x -Hfoo\\\""; do
    echo "TEST: gh pr create $spelling, cwd on unmarked main -> BLOCK"
    run_hook "gh pr create $spelling"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2): $spelling kept the bare -H head"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done

for spelling in "--head feat/X --body \\\"see -Hint: y\\\"" "--head feat/X -H: --base main" "--head feat/X -dH=: --base main" "-H feat/X --body \\\"see -Hint: y\\\""; do
    echo "TEST: gh pr create $spelling, cwd on unmarked main -> BLOCK"
    run_hook "gh pr create $spelling"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2): $spelling kept the head"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done
for spelling in "--body \\\"see -Hint: y\\\"" "-H: --base main" "-dH=: --base main"; do
    echo "TEST: gh pr create $spelling, marker on the cwd branch -> BLOCK"
    run_hook "gh pr create $spelling" "$WORKTREE"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2): $spelling judged the cwd branch"
    else
        fail "expected exit 2 on $spelling, got rc=$rc" "out: $out"
    fi
done

echo "TEST: --head feat/X, no marker -> allow"
rm -f "$(marker_for feat/X)"
run_hook "gh pr create --head feat/X --base main"
if [ "$rc" -eq 0 ]; then
    pass "allowed (exit 0) when no marker for head branch"
else
    fail "expected exit 0, got rc=$rc" "out: $out"
fi

echo "TEST: --head claude/backup-6584-x (no marker by design) -> BLOCK"
rm -f "$(marker_for claude/backup-6584-x)"
run_hook "gh pr create --head claude/backup-6584-x --base main"
if [ "$rc" -eq 2 ] && [[ "$out" == *"backup"* ]]; then
    pass "a worktree backup ref is refused as a PR head even with no marker"
else
    fail "expected exit 2 naming the backup ref, got rc=$rc" "out: $out"
fi
echo "TEST: --head owner:claude/backup-6584-x (fork form) -> BLOCK"
run_hook "gh pr create --head somefork:claude/backup-6584-x --base main"
if [ "$rc" -eq 2 ]; then
    pass "fork-form backup head is refused too"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi
echo "TEST: --head claude/feature-x and claude/backup-x (not the backup shape), no marker -> allow"
run_hook "gh pr create --head claude/feature-x --base main"
rc_feature=$rc
run_hook "gh pr create --head claude/backup-x --base main"
if [ "$rc_feature" -eq 0 ] && [ "$rc" -eq 0 ]; then
    pass "only the exact backup shape is refused"
else
    fail "expected exit 0 for both, got feature=$rc_feature backup-x=$rc" "out: $out"
fi

echo "TEST: no --head, marker on current branch (SHA match) -> BLOCK (fall-back not regressed)"
git -C "$REPO" worktree remove --force "$WORKTREE" 2>/dev/null || true
git -C "$REPO" checkout -q feat/X
head_sha=$(git -C "$REPO" rev-parse HEAD)
m=$(marker_for "feat/X")
mkdir -p "$(dirname "$m")"
printf '%s | %s\n' "2026-05-31T00:00:00+00:00" "$head_sha" > "$m"
run_hook "gh pr create --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) via project_dir fall-back with SHA match"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi
rm -f "$m"

echo "TEST: unrelated command -> allow (exit 0)"
write_marker "feat/X"
run_hook "git status"
if [ "$rc" -eq 0 ]; then
    pass "allowed (exit 0) for non gh-pr-create command"
else
    fail "expected exit 0, got rc=$rc" "out: $out"
fi

echo "TEST: gh  pr   create (extra whitespace), marker present -> BLOCK"
write_marker "feat/X"
run_hook "gh  pr   create --head feat/X --base main"
if [ "$rc" -eq 2 ]; then
    pass "blocked (exit 2) on extra-whitespace 'gh  pr   create'"
else
    fail "expected exit 2, got rc=$rc" "out: $out"
fi

echo "TEST: matcher regex uses POSIX bracket classes only (no GNU-only escapes)"
matcher_line=$(grep -F "grep -qE" "$HOOK" | grep -F "create" || true)
if [ -z "$matcher_line" ]; then
    fail "could not locate the anchored 'grep -qE ... create' matcher in $HOOK"
elif [ "${matcher_line//\\/}" != "$matcher_line" ]; then
    fail "matcher contains a backslash escape (GNU-only, inert on BSD grep)" "line: $matcher_line"
else
    pass "matcher is backslash-free (POSIX bracket classes only)"
fi

echo "TEST: non-command-position / near-miss spellings -> allow (exit 0)"
neg_labels="string-literal comment ghx-prefix pr-created"
set -- \
    'echo \"gh pr create --head feat/X\"' \
    '# TODO: gh pr create --head feat/X later' \
    'ghx pr create --head feat/X' \
    'gh pr created --head feat/X'
for label in $neg_labels; do
    run_hook "$1"
    if [ "$rc" -eq 0 ]; then
        pass "allowed (exit 0) for negative case: $label"
    else
        fail "negative case '$label' matched (rc=$rc)" "out: $out"
    fi
    shift
done

echo "TEST: argument-less invocations ending on a metacharacter -> BLOCK"
fallback_sha=$(git -C "$REPO" rev-parse HEAD)
fallback_marker=$(marker_for "feat/X")
mkdir -p "$(dirname "$fallback_marker")"
printf '%s | %s\n' "2026-05-31T00:00:00+00:00" "$fallback_sha" > "$fallback_marker"
# shellcheck disable=SC2016  # literal $( in a command STRING, not an expansion
for meta_cmd in 'gh pr create;' 'gh pr create>out.txt' 'gh pr create&&echo done' '$(gh pr create)'; do
    run_hook "$meta_cmd"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2) on '$meta_cmd'"
    else
        fail "'$meta_cmd' did not match the gate (rc=$rc)" "out: $out"
    fi
done

echo "TEST: brace/reserved-word/wrapper command positions -> BLOCK"
write_marker "feat/X"
# shellcheck disable=SC2016  # literal shell syntax in a command STRING
for pos_cmd in \
    '{ gh pr create --head feat/X --base main; }' \
    'if gh pr create --head feat/X --base main; then echo ok; fi' \
    '! gh pr create --head feat/X --base main' \
    'then gh pr create --head feat/X --base main' \
    'sudo gh pr create --head feat/X --base main' \
    'env FOO=1 gh pr create --head feat/X --base main' \
    'timeout 60 gh pr create --head feat/X --base main' \
    'xargs -I{} gh pr create --head feat/X --base main'
do
    run_hook "$pos_cmd"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2) on '$pos_cmd'"
    else
        fail "'$pos_cmd' slipped the gate (rc=$rc)" "out: $out"
    fi
done

echo "TEST: quoted/searched occurrences stay negative after the widening"
neg2_labels="grep-search git-commit-message"
set -- \
    'grep -n \"gh pr create\" scripts/hooks/x.sh' \
    'git commit -m \"fix gh pr create matcher\"'
for label in $neg2_labels; do
    run_hook "$1"
    if [ "$rc" -eq 0 ]; then
        pass "allowed (exit 0) for negative case: $label"
    else
        fail "negative case '$label' matched (rc=$rc)" "out: $out"
    fi
    shift
done

echo "TEST: gh global options and the pr new alias -> BLOCK"
write_marker "feat/X"
for gopt_cmd in \
    'gh --repo a/b pr create --head feat/X --base main' \
    'gh -R a/b pr create --head feat/X --base main' \
    'gh --repo=a/b pr create --head feat/X --base main' \
    'gh --repo a/b --hostname h.example pr create --head feat/X --base main' \
    'gh pr new --head feat/X --base main' \
    'gh -R a/b pr new --head feat/X --base main' \
    'sudo gh --repo a/b pr create --head feat/X --base main'
do
    run_hook "$gopt_cmd"
    if [ "$rc" -eq 2 ]; then
        pass "blocked (exit 2) on '$gopt_cmd'"
    else
        fail "'$gopt_cmd' slipped the gate (rc=$rc)" "out: $out"
    fi
done

echo "TEST: gh global options on other subcommands stay negative"
for gneg_cmd in \
    'gh --repo a/b pr view --head feat/X' \
    'gh -R a/b pr newest --head feat/X' \
    'gh --repo a/b release create --head feat/X' \
    'gh api -X POST pr create --head feat/X' \
    'gh --version; echo pr create --head feat/X' \
    'gh --version && echo pr new --head feat/X' \
    'gh --version | grep pr create --head feat/X'
do
    run_hook "$gneg_cmd"
    if [ "$rc" -eq 0 ]; then
        pass "allowed (exit 0) for '$gneg_cmd'"
    else
        fail "negative '$gneg_cmd' matched (rc=$rc)" "out: $out"
    fi
done

echo "TEST: PreToolUse and PostToolUse matchers are byte-identical"
twin="$SCRIPT_DIR/trigger-cr-on-pr-create.sh"
this_matcher=$(grep -F "grep -qE" "$HOOK" | grep -F "pr[[:space:]]+(create|new)" || true)
twin_matcher=$(grep -F "grep -qE" "$twin" | grep -F "pr[[:space:]]+(create|new)" || true)
if [ -z "$this_matcher" ] || [ -z "$twin_matcher" ]; then
    fail "could not locate the matcher line in one of the twins"
elif [ "$this_matcher" = "$twin_matcher" ]; then
    pass "both twins carry the identical matcher line"
else
    fail "the twins' matcher lines differ" "this: $this_matcher
    twin: $twin_matcher"
fi

echo "TEST: payload cwd selects the repo whose marker is checked"

mk_repo() {
    local d="$1" b="$2"
    git init -q --initial-branch=main "$d" 2>/dev/null || {
        git init -q "$d"
        git -C "$d" symbolic-ref HEAD refs/heads/main || true
    }
    git -C "$d" config user.email t@test.com
    git -C "$d" config user.name test
    git -C "$d" commit -q --allow-empty -m init
    git -C "$d" checkout -q -b "$b"
}

mark_head() {
    local d="$1" b="$2" g m
    g=$(git -C "$d" rev-parse --git-common-dir)
    case "$g" in /*|?:/*|?:\\*) ;; *) g="$d/$g" ;; esac
    m="$g/cr-pending/$b"
    mkdir -p "$(dirname "$m")"
    printf '%s | %s\n' "2026-05-31T00:00:00+00:00" "$(git -C "$d" rev-parse HEAD)" > "$m"
}

FOREIGN="$TMP_ROOT/foreign"
mk_repo "$FOREIGN" "feat/foreign"
mark_head "$FOREIGN" "feat/foreign"
write_marker "feat/X"

run_hook "gh pr create --base main" "$FOREIGN"
if [ "$rc" -eq 2 ]; then
    pass "cwd=foreign repo with marker -> blocked (exit 2)"
else
    fail "expected exit 2 for foreign repo with marker, got rc=$rc" "out: $out"
fi
case "$out" in
    *"Automated review pending for feat/foreign"*) pass "stderr names the FOREIGN repo branch" ;;
    *) fail "expected the foreign branch in stderr" "out: $out" ;;
esac

git -C "$FOREIGN" checkout -q -b feat/X
run_hook "gh pr create --base main" "$FOREIGN"
if [ "$rc" -eq 0 ]; then
    pass "cwd=foreign repo, no marker there, same-name himmel marker -> allowed"
else
    fail "expected exit 0 (no cross-repo false block), got rc=$rc" "out: $out"
fi

run_hook "gh pr create --base main"
if [ "$rc" -eq 2 ]; then
    pass "no cwd in payload -> CLAUDE_PROJECT_DIR fall-back unchanged"
else
    fail "expected exit 2 via fall-back, got rc=$rc" "out: $out"
fi

mkdir -p "$TMP_ROOT/plain"
run_hook "gh pr create --base main" "$TMP_ROOT/plain"
if [ "$rc" -eq 2 ]; then
    pass "non-work-tree cwd -> CLAUDE_PROJECT_DIR fall-back"
else
    fail "expected exit 2 via fall-back for a non-work-tree cwd, got rc=$rc" "out: $out"
fi

FOREIGN2="$TMP_ROOT/foreign2"
mk_repo "$FOREIGN2" "feat/tool"
mark_head "$FOREIGN2" "feat/tool"
run_hook "gh pr create --base main" "$FOREIGN" "$FOREIGN2"
if [ "$rc" -eq 2 ]; then
    pass ".tool_input.cwd wins over .cwd (exit 2)"
else
    fail "expected exit 2 from .tool_input.cwd, got rc=$rc" "out: $out"
fi
case "$out" in
    *"Automated review pending for feat/tool"*) pass "stderr names the .tool_input.cwd repo's branch" ;;
    *) fail "expected feat/tool in stderr" "out: $out" ;;
esac

PRIMARY2="$TMP_ROOT/primary2"
mk_repo "$PRIMARY2" "feat/y"
git -C "$PRIMARY2" checkout -q main
WT2="$TMP_ROOT/wt-featy"
git -C "$PRIMARY2" worktree add -q "$WT2" feat/y
mark_head "$WT2" "feat/y"
run_hook "gh pr create --base main" "$WT2" "" "$PRIMARY2"
if [ "$rc" -eq 2 ]; then
    pass "cwd=himmel worktree with marker, no --head -> blocked (2.4 tightening)"
else
    fail "expected exit 2 for the worktree cwd, got rc=$rc" "out: $out"
fi
run_hook "gh pr create --base main" "$PRIMARY2" "" "$PRIMARY2"
if [ "$rc" -eq 0 ]; then
    pass "cwd=primary on main (no marker) -> allowed"
else
    fail "expected exit 0 for the primary cwd, got rc=$rc" "out: $out"
fi

run_hook "gh pr create --base main" "$FOREIGN2" "$TMP_ROOT/plain"
if [ "$rc" -eq 2 ]; then
    pass "non-work-tree .tool_input.cwd falls through to a valid .cwd"
else
    fail "expected exit 2 via the .cwd candidate, got rc=$rc" "out: $out"
fi

jq_bin=$(command -v jq 2>/dev/null || true)
git_bin=$(command -v git 2>/dev/null || true)
if [ -z "$jq_bin" ]; then
    echo "  SKIP: no jq on this box — the fallback IS the only path here"
elif [ "$(dirname "$jq_bin")" = "$(dirname "$git_bin")" ]; then
    echo "  SKIP: jq shares a directory with git — cannot build a jq-less PATH"
else
    nojq_path=$(printf '%s' "$PATH" | tr ':' '\n' | grep -v -x -F "$(dirname "$jq_bin")" | tr '\n' ':' | sed 's/:$//')
    if PATH="$nojq_path" command -v jq >/dev/null 2>&1; then
        echo "  SKIP: jq still resolvable after pruning its directory from PATH"
    else
        jqless_payload="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr create --base main\",\"cwd\":\"$TMP_ROOT/plain\"},\"cwd\":\"$FOREIGN2\"}"
        rc=0
        out=$(printf '%s' "$jqless_payload" | PATH="$nojq_path" CLAUDE_PROJECT_DIR="$PROJECT_DIR" bash "$HOOK" 2>&1) || rc=$?
        if [ "$rc" -eq 2 ]; then
            pass "jq-less fallback offers every payload cwd as a candidate"
        else
            fail "jq-less fallback lost the valid .cwd (rc=$rc)" "out: $out"
        fi
        jqless_order="{\"cwd\":\"$FOREIGN\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr create --base main\",\"cwd\":\"$FOREIGN2\"}}"
        rc=0
        out=$(printf '%s' "$jqless_order" | PATH="$nojq_path" CLAUDE_PROJECT_DIR="$PROJECT_DIR" bash "$HOOK" 2>&1) || rc=$?
        if [ "$rc" -eq 2 ]; then
            pass "jq-less fallback keeps .tool_input.cwd ahead of a earlier-serialized .cwd"
        else
            fail "jq-less fallback took raw key order over precedence (rc=$rc)" "out: $out"
        fi
    fi
fi

echo "TEST: --repo nwo divergence -> advisory only; the marker still decides"

FOREIGN3="$TMP_ROOT/foreign3"
mk_repo "$FOREIGN3" "feat/none"

fr1a() {
    local label="$1" dir="$2" origin="$3" command="$4" want="$5" want_adv="$6"
    git -C "$dir" remote remove origin 2>/dev/null || true
    if [ "$origin" != "-" ]; then git -C "$dir" remote add origin "$origin"; fi
    run_hook "$command" "$dir"
    if [ "$rc" -ne "$want" ]; then
        fail "FR1a $label: expected exit $want, got rc=$rc" "out: $out"
        return
    fi
    case "$out" in
        *"advisory: --repo"*) local saw=yes ;;
        *)                    local saw=no ;;
    esac
    if [ "$saw" = "$want_adv" ]; then
        pass "FR1a $label: exit $want, advisory=$saw"
    else
        fail "FR1a $label: expected advisory=$want_adv, saw=$saw" "out: $out"
    fi
}

fr1a "https + .git"     "$FOREIGN2" "https://github.com/owner/name.git" "gh pr create --repo owner/name --base main"  2 no
fr1a "ssh + case-fold"  "$FOREIGN2" "git@github.com:owner/name"         "gh pr create --repo Owner/Name --base main"  2 no
fr1a "equals form"      "$FOREIGN2" "https://github.com/owner/name"     "gh pr create --repo=owner/name --base main"  2 no
fr1a "fork/upstream"    "$FOREIGN2" "https://github.com/owner/name"     "gh pr create --repo other/thing --base main" 2 yes
fr1a "fork/upstream -R" "$FOREIGN2" "https://github.com/owner/name"     "gh pr create -R other/thing --base main"     2 yes
fr1a "no origin remote" "$FOREIGN2" "-"                                 "gh pr create --repo owner/name --base main"  2 yes
fr1a "no --repo at all" "$FOREIGN2" "https://github.com/owner/name"     "gh pr create --base main"                    2 no
fr1a "diverge, no marker" "$FOREIGN3" "https://github.com/owner/name" "gh pr create --repo other/thing --base main" 0 yes
fr1a "match, no marker"   "$FOREIGN3" "https://github.com/owner/name" "gh pr create --repo owner/name --base main"  0 no

echo "TEST: unreadable HEAD (git rev-parse HEAD fails empty), marker present -> DENY (rc=2), names the cause"
UNREADABLE="$TMP_ROOT/unreadable"
mk_repo "$UNREADABLE" "feat/X"
mark_head "$UNREADABLE" "feat/X"
REAL_GIT=$(command -v git)
GIT_STUB_DIR="$TMP_ROOT/git-stub"
mkdir -p "$GIT_STUB_DIR"
cat > "$GIT_STUB_DIR/git" <<STUBEOF
#!/usr/bin/env bash
if [ "\$1" = "-C" ] && [ "\$2" = "$UNREADABLE" ] && [ "\$3" = "rev-parse" ] && [ "\$4" = "HEAD" ] && [ "\$#" -eq 4 ]; then
    echo "fatal: simulated unreadable HEAD (test stub)" >&2
    exit 128
fi
exec "$REAL_GIT" "\$@"
STUBEOF
chmod +x "$GIT_STUB_DIR/git"
GIT_STUB_PATH="$(cygpath -u "$GIT_STUB_DIR" 2>/dev/null || printf '%s' "$GIT_STUB_DIR")"
rc=0
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr create --base main"}}' \
    | PATH="$GIT_STUB_PATH:$PATH" CLAUDE_PROJECT_DIR="$UNREADABLE" bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 2 ]; then
    pass "unreadable HEAD with marker -> denied (exit 2), not fail-open"
else
    fail "expected exit 2 (fail-closed), got rc=$rc" "out: $out"
fi
case "$out" in
    *"cannot read HEAD"*) pass "stderr names the cause (cannot read HEAD)" ;;
    *) fail "expected 'cannot read HEAD' in stderr" "out: $out" ;;
esac

echo "TEST: unreadable HEAD (git rev-parse HEAD fails empty), NO marker -> allow (do not over-correct)"
g=$(git -C "$UNREADABLE" rev-parse --git-common-dir)
case "$g" in /*|?:/*|?:\\*) ;; *) g="$UNREADABLE/$g" ;; esac
rm -f "$g/cr-pending/feat/X"
rc=0
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr create --base main"}}' \
    | PATH="$GIT_STUB_PATH:$PATH" CLAUDE_PROJECT_DIR="$UNREADABLE" bash "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then
    pass "unreadable HEAD with no marker -> still allowed"
else
    fail "expected exit 0 (no marker means nothing pending), got rc=$rc" "out: $out"
fi

write_marker "feat/X"
# shellcheck disable=SC2016  # literal $( in the command under test
for q in 'echo \"; gh pr create --head feat/X --base main\"' "echo '; gh pr create --head feat/X --base main'" "echo '\$(gh pr create --head feat/X --base main)'" 'echo \"x | gh pr create --head feat/X --base main\"' "gh'x' pr create --head feat/X --base main"; do
    echo "TEST: quoted separator ($q), marker present -> allow"
    run_hook "$q"
    if [ "$rc" -eq 0 ]; then
        pass "not blocked for a separator inside quotes: $q"
    else
        fail "expected exit 0, got rc=$rc" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal $( in the command under test
for q in 'echo x; gh pr create --head feat/X --base main' 'echo \"$(gh pr create --head feat/X --base main)\"' "echo 'x' && gh pr create --head feat/X --base main" 'echo \"unterminated; gh pr create --head feat/X --base main' 'echo \"$(printf \"%s\" x; gh pr create --head feat/X --base main)\"' 'gh pr create\"\" --head feat/X --base main' 'gh pr \"create\" --head feat/X --base main' "gh '' pr create --head feat/X --base main"; do
    echo "TEST: real invocation beside quotes ($q), marker present -> BLOCK"
    run_hook "$q"
    if [ "$rc" -eq 2 ]; then
        pass "blocked for a real invocation: $q"
    else
        fail "expected exit 2, got rc=$rc" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal $' and quotes in the commands under test
for q in "# don't skip this\ngh pr create --head feat/X --base main\n# that's all" "echo \$'\\\\'' ; gh pr create --head feat/X --base main ; echo \\\\'" "cat <<EOF\ndon't\nEOF\ngh pr create --head feat/X --base main\ncat <<EOF\nit's\nEOF"; do
    echo "TEST: balanced-quote misparse ($q), marker present -> BLOCK"
    run_hook "$q"
    if [ "$rc" -eq 2 ]; then
        pass "blocked despite a balanced quote misparse: $q"
    else
        fail "expected exit 2, got rc=$rc" "cmd: $q out: $out"
    fi
done

# shellcheck disable=SC2016  # literal quotes in the commands under test
for q in "bash -c 'cd x && gh pr create --head feat/X --base main'" 'eval \"true; gh pr create --head feat/X --base main\"' 'timeout 60 bash -c \"true && gh pr create --head feat/X --base main\"' "sh -c '(gh pr create --head feat/X --base main)'" "bash -euc 'true; gh pr create --head feat/X --base main'" 'sh -ec \"cd x && gh pr create --head feat/X --base main\"'; do
    echo "TEST: nested-shell body ($q), marker present -> BLOCK"
    run_hook "$q"
    if [ "$rc" -eq 2 ]; then
        pass "blocked for a nested-shell body: $q"
    else
        fail "expected exit 2, got rc=$rc" "cmd: $q out: $out"
    fi
done

# shellcheck disable=SC2016  # literal quotes in the commands under test
for q in "bash \\\"-c\\\" 'true; gh pr create --head feat/X --base main'" "bash\\t-c 'true; gh pr create --head feat/X --base main'" "eval\\t\\\"true; gh pr create --head feat/X --base main\\\"" 'bash -c\"cd x && gh pr create --head feat/X --base main\"' "sh -c'true; gh pr create --head feat/X --base main'" "e\\\\val 'true; gh pr create --head feat/X --base main'" "bash -\\\\c 'true; gh pr create --head feat/X --base main'"; do
    echo "TEST: disguised nested-shell body ($q), marker present -> BLOCK"
    run_hook "$q"
    if [ "$rc" -eq 2 ]; then
        pass "blocked for a disguised nested-shell body: $q"
    else
        fail "expected exit 2, got rc=$rc" "cmd: $q out: $out"
    fi
done

SKIP_CR=1 run_hook 'gh pr create --head feat/X'
if [ "$rc" = 2 ]; then pass "inactive marker retained"; else fail "inactive marker skipped" "$out"; fi
export HIMMEL_REPO="$TMP_ROOT/anchor"
mkdir -p "$HIMMEL_REPO/scripts/cr"
cat > "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" <<'STUB'
if [ "$1" = active ]; then exit 0; fi
[ "$*" = "verify --branch main --tip $(git rev-parse main) --record-only" ] && [ -f .git/good ]
STUB
git -C "$REPO" checkout -q main
git clone -q --bare "$REPO" "$TMP_ROOT/remote"
git -C "$REPO" remote remove origin 2>/dev/null || :
git -C "$REPO" remote add origin "$TMP_ROOT/remote"
rm -f "$(marker_for main)" "$(marker_for feat/X)"
cert_create() {
    local start=$SECONDS
    run_hook "gh pr create $2" "$REPO"
    if [ "$rc" = "$1" ] && [ $((SECONDS-start)) -lt 30 ]; then pass "PR create $2 exit $rc"; else fail "PR create $2 exit $rc" "$out"; fi
}
cert_create 2 ""
git -C "$REPO" remote set-url origin https://github.com/owner/project.git
git -C "$REPO" config "url.$TMP_ROOT/remote.insteadOf" https://github.com/owner/project.git
cert_create 2 "--head Owner:main"
cert_create 0 "--head fork:main"
touch "$REPO/.git/good"
cert_create 0 "--head owner:main"
cert_create 0 ""
cert_create 2 "--head feat/X"
if [[ "$out" == *"checked out"* ]]; then pass "checkout hint"; else fail "missing checkout hint" "$out"; fi
git -C "$REPO" -c user.name=fixture -c user.email=fixture commit --allow-empty -qm advance
cert_create 2 ""
rm "$REPO/.git/good"
SKIP_CR=1 git -C "$REPO" push -q origin main
cert_create 2 ""
SKIP_CR=1 cert_create 0 ""
SKIP_CR=1 cert_create 2 "--head claude/backup-42-topic"
mkdir -p "$REPO/scripts/cr"
cp "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh" "$REPO/scripts/cr/"
git -C "$REPO" add scripts
git -C "$REPO" -c user.name=fixture -c user.email=fixture commit -qm activate
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
rm "$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
cert_create 2 ""
echo broken > "$REPO/.git/refs/remotes/origin/main"
cert_create 0 ""

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
