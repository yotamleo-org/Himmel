# Shared fixture + harness for the block-write-into-main-checkout suite family.
# SOURCED by test-block-write-into-main-checkout.sh and its
# sibling shards test-block-write-into-main-checkout-<family>.sh; not a suite
# itself (no test- prefix, so CI does not discover it). Source it from the
# shard's own dir:  . "$(dirname "$0")/lib-test-write-fence.sh"
# It sets the same `set -uo pipefail`, builds the fixture repos under the REAL
# $HOME (see FIXTURE RULE in test-block-write-into-main-checkout.sh), and
# defines ok/bad/_run/check_both/check_both_reason/check_one. The caller prints
# the pass/fail summary itself.
# shellcheck shell=bash
# sourced-lib
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
DIRECT="$HOOKS/block-write-into-main-checkout.sh"
FENCE="$HOOKS/block-terminal-write-fence.sh"
[ -f "$DIRECT" ] || { echo "guard not found: $DIRECT" >&2; exit 1; }
[ -f "$FENCE" ]  || { echo "guard not found: $FENCE" >&2; exit 1; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }
command -v jq  >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

# shellcheck source=lib-fixture-root.sh
. "$HOOKS/lib-fixture-root.sh"
_FROOT=$(fixture_root) || exit 1
# prim-ok: the fixture must live under the fixture root (not TMPDIR) so the fence sees the intended layout
FIX=$(mktemp -d "$_FROOT/.himmel-2526-fencefix-XXXXXX") || exit 1
TMPFIX=""
trap 'rm -rf "$FIX" "$TMPFIX"' EXIT

export HOME="$FIX/home"
mkdir -p "$HOME"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
git config --global user.email t@example.invalid
git config --global user.name t
unset CODEX_EXTERNAL_WRITES_OK 2>/dev/null || true
unset EDIT_ON_MAIN_OK 2>/dev/null || true

_fixture_die() {
    echo "FIXTURE SETUP FAILED: $1 — aborting; rows would test a missing fixture, not the intended checkout topology" >&2
    exit 1
}

mkrepo_committed() {
    git init -q -b "$2" "$1" >/dev/null 2>&1 || _fixture_die "git init -b $2 $1"
    mkdir -p "$1/scripts/hooks" "$1/handovers" || _fixture_die "mkdir under $1"
    : > "$1/README.md" || _fixture_die "create $1/README.md"
    git -C "$1" add README.md >/dev/null 2>&1 || _fixture_die "git add in $1"
    git -C "$1" commit -q -m init >/dev/null 2>&1 || _fixture_die "git commit in $1"
}

mkrepo_committed "$FIX/primary" main
echo ".single-writer" >> "$FIX/primary/.git/info/exclude"

git -C "$FIX/primary" worktree add -q -b feat/x "$FIX/wt" >/dev/null 2>&1 \
    || _fixture_die "git worktree add feat/x $FIX/wt"

mkrepo_committed "$FIX/featprimary" feat/y

mkdir -p "$FIX/Docs"
mkrepo_committed "$FIX/Docs/Primary" main

mkrepo_committed "$FIX/swrepo" main
touch "$FIX/swrepo/.single-writer"

# prim-ok: the hardcoded /tmp prefix is the assertion (see above); tmpdir honours TMPDIR and would break the row on macOS
TMPFIX=$(mktemp -d /tmp/himmel-2526-bwimc-tmpfix.XXXXXX) || exit 1
mkrepo_committed "$TMPFIX/primary" main

printf 'orig\n' > "$FIX/primary/existing.txt"
ln -sf "$FIX/primary/existing.txt" "$FIX/wt/link-to-primary.txt"

printf 'a\n' > "$FIX/primary/test-ws5-invariants.sh"
printf 'a\n' > "$FIX/primary/run-shell-tests.sh"

printf 'wt\n'   > "$FIX/wt/wtfile.txt"
printf 'wt\n'   > "$FIX/wt/z.txt"
printf 'orig\n' > "$FIX/primary/a.txt"
mkdir -p "$FIX/primary/somedir"
printf 'orig\n' > "$FIX/primary/somedir/inner.txt"
ln -sfn "$FIX/primary/somedir" "$FIX/wt/dirlink"
ln -sfn "$FIX/primary/somedir" "$FIX/wt/2"
ln -sf "$FIX/wt/wtfile.txt" "$FIX/primary/link-to-wt.txt"
mkdir -p "$FIX/wt/somedir"
printf 'w\n' > "$FIX/wt/somedir/inner.txt"
ln -sfn "$FIX/wt/somedir" "$FIX/primary/dirlink-out"
mkdir -p "$FIX/wt/realsub"
ln -sfn "$FIX/wt/realsub" "$FIX/wt/wtdirlink"
mkdir -p "$FIX/wt/childdir"
ln -sf "$FIX/primary/a.txt" "$FIX/wt/childdir/z.txt"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

_run() {
    local script="$1" json="$2" hookpwd="${3:-}" rc got
    if [ -n "$hookpwd" ]; then
        ( cd "$hookpwd" && printf '%s' "$json" | bash "$script" >/dev/null 2>&1 )
        rc=$?
    else
        printf '%s' "$json" | bash "$script" >/dev/null 2>&1
        rc=$?
    fi
    case "$rc" in
        0) got=allow ;;
        2) got=block ;;
        *) got="?(rc=$rc)" ;;
    esac
    [ -z "${BWIMC_REPLAY:-}" ] || ( cd "${hookpwd:-.}" && bwimc_replay_row "${0##*/}" "-" "$script" "$json" )
    printf '%s' "$got"
}
# shellcheck source=lib/bash-ast-replay-bwimc.sh
[ -z "${BWIMC_REPLAY:-}" ] || . "$HOOKS/lib/bash-ast-replay-bwimc.sh"

check_both() {
    local label="$1" expect="$2" json="$3" hookpwd="${4:-}"
    local got
    got=$(_run "$DIRECT" "$json" "$hookpwd")
    if [ "$got" = "$expect" ]; then ok "$label (direct-exec)"; else bad "$label (direct-exec) — expected $expect got $got"; fi
    got=$(_run "$FENCE" "$json" "$hookpwd")
    if [ "$got" = "$expect" ]; then ok "$label (sourced/codex)"; else bad "$label (sourced/codex) — expected $expect got $got"; fi
}

_run_stderr() {
    local script="$1" json="$2" hookpwd="${3:-}"
    if [ -n "$hookpwd" ]; then
        ( cd "$hookpwd" && { printf '%s' "$json" | bash "$script" >/dev/null; } 2>&1 )
    else
        { printf '%s' "$json" | bash "$script" >/dev/null; } 2>&1
    fi
}

_check_one_reason() {
    local label="$1" script="$2" json="$3" needle="$4" hookpwd="${5:-}"
    local got err
    got=$(_run "$script" "$json" "$hookpwd")
    if [ "$got" != block ]; then
        bad "$label — expected block got $got"
        return 0
    fi
    err=$(_run_stderr "$script" "$json" "$hookpwd")
    case "$err" in
        *"$needle"*) ok "$label" ;;
        *) bad "$label — deny reason missing [$needle]; got: $(printf '%s' "$err" | tr '\n' '|' | cut -c1-200)" ;;
    esac
}

check_both_reason() {
    local label="$1" json="$2" needle="$3" hookpwd="${4:-}"
    _check_one_reason "$label (direct-exec)" "$DIRECT" "$json" "$needle" "$hookpwd"
    _check_one_reason "$label (sourced/codex)" "$FENCE" "$json" "$needle" "$hookpwd"
}

check_one() {
    local label="$1" script="$2" expect="$3" json="$4" hookpwd="${5:-}"
    local got
    got=$(_run "$script" "$json" "$hookpwd")
    if [ "$got" = "$expect" ]; then ok "$label"; else bad "$label — expected $expect got $got"; fi
}

_subst_row() {
    local j
    j="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$3" | jq -Rs .),\"cwd\":\"${4:-$FIX/wt}\"}}"
    check_both "$1" "$2" "$j"
}
_PR="$FIX/primary"; _WR="$FIX/wt"
