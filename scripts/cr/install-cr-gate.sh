#!/usr/bin/env bash
# Install himmel's pre-push CR marker gate into a FOREIGN git repo (an
# adopter's repo, or a throwaway clone for an upstream PR). Unlike
# scripts/hooks/install-cr-pre-push-legacy.sh (which writes pre-push.legacy,
# a pre-commit migration slot a foreign repo never chains, and self-locates
# the gate from the TARGET's own primary worktree — absent in a foreign
# clone, so it fails closed on every push), this writes the REAL pre-push
# slot with an absolute himmel gate path baked in at install time.
#
# Usage: install-cr-gate.sh --target <path> [--remove] [--status] [--force] [-h|--help]
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OWNER_MARKER="# himmel-cr-gate-v1"

is_himmel_hook() {
    [ -f "$1" ] || return 1
    sed -n '2p' "$1" 2>/dev/null | grep -Fxq "$OWNER_MARKER"
}

usage() {
    cat <<'USAGE'
Usage: install-cr-gate.sh --target <path> [--remove] [--status] [--force] [--impl-family <family>] [-h|--help]
  --impl-family  also record the target's current branch as implemented by <family>
                 (scripts/cr/set-impl-family.sh), turning on review gate 3c there
USAGE
}

TARGET=""
DO_REMOVE=0
DO_STATUS=0
FORCE=0
IMPL_FAMILY=""
WANT_FAMILY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --target)
            [ $# -ge 2 ] || { echo "install-cr-gate: --target requires a value" >&2; usage >&2; exit 2; }
            TARGET="$2"; shift 2 ;;
        --target=*) TARGET="${1#--target=}"; shift ;;
        --remove) DO_REMOVE=1; shift ;;
        --status) DO_STATUS=1; shift ;;
        --force) FORCE=1; shift ;;
        --impl-family)
            [ $# -ge 2 ] && [ "${2#-}" = "$2" ] || { echo "install-cr-gate: --impl-family requires a value" >&2; usage >&2; exit 2; }
            IMPL_FAMILY="$2"; WANT_FAMILY=1; shift 2 ;;
        --impl-family=*) IMPL_FAMILY="${1#--impl-family=}"; WANT_FAMILY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "install-cr-gate: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done
if [ -z "$TARGET" ]; then
    echo "install-cr-gate: --target <path> is required" >&2
    usage >&2
    exit 2
fi
if [ "$WANT_FAMILY" -eq 1 ] && [ -z "$IMPL_FAMILY" ]; then
    echo "install-cr-gate: --impl-family requires a non-empty value" >&2
    usage >&2
    exit 2
fi
if [ "$WANT_FAMILY" -eq 1 ] && { [ "$DO_STATUS" -eq 1 ] || [ "$DO_REMOVE" -eq 1 ]; }; then
    echo "install-cr-gate: --impl-family applies to an install only, not --status/--remove" >&2
    exit 2
fi

if ! git -C "$TARGET" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "install-cr-gate: $TARGET is not a git work tree" >&2
    exit 2
fi
target_common_dir=$(git -C "$TARGET" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
    echo "install-cr-gate: cannot resolve git-common-dir of $TARGET" >&2
    exit 2
}

git_hooks_dir=$(git -C "$TARGET" rev-parse --path-format=absolute --git-path hooks 2>/dev/null) || git_hooks_dir=""
[ -n "$git_hooks_dir" ] || {
    echo "install-cr-gate: cannot resolve the effective hooks dir of $TARGET" >&2
    exit 2
}
target_toplevel=$(git -C "$TARGET" rev-parse --path-format=absolute --show-toplevel 2>/dev/null) || target_toplevel=""

_real_dir() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s' "$1"; }
target_common_dir_real=$(_real_dir "$target_common_dir")
target_toplevel_real=$(_real_dir "$target_toplevel")
git_hooks_dir_real=$(_real_dir "$git_hooks_dir")
hooks_dir_shared=0
case "$git_hooks_dir_real/" in
    "$target_common_dir_real"/*) ;;
    "$target_toplevel_real"/*)   ;;
    *) hooks_dir_shared=1 ;;
esac

if [ "$hooks_dir_shared" -eq 1 ]; then
    hooks_dir="$target_common_dir/hooks"
else
    hooks_dir="$git_hooks_dir"
fi
pre_push_hook="$hooks_dir/pre-push"

# shellcheck disable=SC2016  # the single-quoted bodies below are the HOOK's
build_hook_content() {
    printf '#!/usr/bin/env bash\n'
    printf '# himmel-cr-gate-v1\n'
    printf '# himmel-cr-gate-path: %s\n' "$1"
    printf 'set -u\n'
    printf 'gate=%q\n' "$1"
    printf '%s\n' '[ -f "$gate" ] || { echo "himmel CR gate not found at $gate — re-run install-cr-gate.sh --target <this repo>, or '"'"'git push --no-verify'"'"' to bypass" >&2; exit 2; }'
    printf '%s\n' 'exec bash "$gate" "$@"'
}

do_status() {
    if [ ! -e "$pre_push_hook" ]; then
        echo "absent"; exit 0
    fi
    if ! is_himmel_hook "$pre_push_hook"; then
        echo "foreign"; exit 1
    fi
    baked=$(sed -n 's/^# himmel-cr-gate-path: //p' "$pre_push_hook" 2>/dev/null | head -n1)
    if [ -z "$baked" ] || [ ! -f "$baked" ]; then
        echo "stale"; exit 1
    fi
    echo "installed"; exit 0
}

do_remove() {
    if [ ! -e "$pre_push_hook" ]; then
        echo "nothing to remove"; exit 0
    fi
    if ! is_himmel_hook "$pre_push_hook"; then
        echo "install-cr-gate: refusing to remove — $pre_push_hook is not himmel-owned (no $OWNER_MARKER marker)" >&2
        exit 2
    fi
    rm -f "$pre_push_hook" || { echo "install-cr-gate: cannot remove $pre_push_hook" >&2; exit 2; }
    echo "removed"; exit 0
}

do_install() {
    own_common_dir=$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || own_common_dir=""
    if [ -n "$own_common_dir" ] && [ "$target_common_dir" = "$own_common_dir" ]; then
        echo "install-cr-gate: refusing — target's git-common-dir ($target_common_dir) is himmel's own; himmel already has its own pre-push CR wiring (scripts/hooks/install-cr-pre-push-legacy.sh)" >&2
        exit 2
    fi

    if [ "$hooks_dir_shared" -eq 1 ]; then
        hooks_path_any=$(git -C "$TARGET" config --get core.hooksPath 2>/dev/null || true)
        shared_pre_push="$git_hooks_dir/pre-push"
        if [ -f "$shared_pre_push" ] && grep -q 'hooks/pre-push' "$shared_pre_push" 2>/dev/null; then
            echo "install-cr-gate: NOTE: git resolves core.hooksPath=$hooks_path_any from GLOBAL/SYSTEM config, but $shared_pre_push appears to CHAIN to the repo's own pre-push — the gate installed at $pre_push_hook should fire. Confirm with one test push." >&2
        else
            echo "install-cr-gate: WARNING: git resolves core.hooksPath=$hooks_path_any from GLOBAL/SYSTEM config and runs hooks ONLY from there, so it will NOT run $pre_push_hook. $(if [ -f "$shared_pre_push" ]; then echo "$shared_pre_push exists but does not appear to chain to the repo hook."; else echo "There is no $shared_pre_push to chain from."; fi) THE GATE IS INSTALLED BUT INERT until the owner of this machine runs ONE of:" >&2
            echo "  (a) give this repo its own hooks dir:  git -C '$TARGET' config --local core.hooksPath '$hooks_dir'" >&2
            echo "  (b) chain the machine-wide hook, by adding to $shared_pre_push:" >&2
            echo "        repo_hook=\"\$(git rev-parse --path-format=absolute --git-common-dir)/hooks/pre-push\"" >&2
            echo "        [ -x \"\$repo_hook\" ] && [ \"\$repo_hook\" != \"\$0\" ] && exec \"\$repo_hook\" \"\$@\"" >&2
            echo "  install-cr-gate never edits git config or a machine-wide hook on your behalf." >&2
        fi
    fi

    origin_url=$(git -C "$TARGET" remote get-url origin 2>/dev/null || true)
    if [ -n "$origin_url" ]; then
        case "$origin_url" in
            *github.com*) : ;;
            *) echo "install-cr-gate: WARNING: origin ($origin_url) is not github.com — clear-review-marker.sh's post-PR gate is gh-only and fail-closed, so the marker will not be clearable past PR-open on this host" >&2 ;;
        esac
    fi

    if [ -e "$pre_push_hook" ] && ! is_himmel_hook "$pre_push_hook" && [ "$FORCE" -ne 1 ]; then
        echo "install-cr-gate: refusing to overwrite existing non-himmel pre-push hook at $pre_push_hook (use --force to replace it)" >&2
        exit 2
    fi

    himmel_root=$(git -C "$SCRIPT_DIR" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p;1q')
    [ -f "$himmel_root/scripts/hooks/check-cr-before-push.sh" ] || himmel_root=$(dirname "$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)")
    [ -f "$himmel_root/scripts/hooks/check-cr-before-push.sh" ] || { echo "install-cr-gate: cannot locate himmel's primary checkout" >&2; exit 2; }
    baked_gate="$himmel_root/scripts/hooks/check-cr-before-push.sh"

    case "$baked_gate" in
        *[[:cntrl:]]*)
            echo "install-cr-gate: refusing — himmel's gate path contains a control character (newline/tab), which cannot be safely recorded in the generated hook: $(printf '%q' "$baked_gate")" >&2
            exit 2
            ;;
    esac

    new_content=$(build_hook_content "$baked_gate")
    if [ -e "$pre_push_hook" ]; then
        old_content=$(cat "$pre_push_hook" 2>/dev/null || true)
        if [ "$old_content" = "$new_content" ]; then
            echo "already-current"; exit 0
        fi
    fi
    mkdir -p "$hooks_dir" || { echo "install-cr-gate: cannot create hooks directory $hooks_dir" >&2; exit 2; }
    hooks_dir_real=$(_real_dir "$hooks_dir")
    case "$hooks_dir_real/" in
        "$target_common_dir_real"/*|"$target_toplevel_real"/*) ;;
        *)
            echo "install-cr-gate: refusing — $hooks_dir resolves outside $TARGET (via a symlink); installing there would write into a location this repo does not own" >&2
            exit 2
            ;;
    esac
    tmp_hook="$pre_push_hook.himmel-tmp.$$"
    printf '%s\n' "$new_content" > "$tmp_hook" || { rm -f "$tmp_hook"; echo "install-cr-gate: cannot write $pre_push_hook" >&2; exit 2; }
    chmod +x "$tmp_hook" || { rm -f "$tmp_hook"; echo "install-cr-gate: cannot make $pre_push_hook executable" >&2; exit 2; }
    # prim-ok: the hook must be executable before it is published (atomic_write publishes a private 0600 file, and git skips a non-executable pre-push); T23 also runs a copy with no scripts/lib
    mv -f "$tmp_hook" "$pre_push_hook" || { rm -f "$tmp_hook"; echo "install-cr-gate: cannot install $pre_push_hook" >&2; exit 2; }
    echo "installed"; exit 0
}

if [ "$DO_STATUS" -eq 1 ]; then
    do_status
elif [ "$DO_REMOVE" -eq 1 ]; then
    do_remove
else
    ( do_install ); install_rc=$?
    [ "$install_rc" -eq 0 ] || exit "$install_rc"
    if [ "$WANT_FAMILY" -eq 1 ]; then
        ( CDPATH='' cd -P -- "$TARGET" && bash "$SCRIPT_DIR/set-impl-family.sh" "$IMPL_FAMILY" ) || exit $?
    fi
fi
