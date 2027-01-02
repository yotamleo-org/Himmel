#!/usr/bin/env bash
# check-update-available.sh — SessionStart hook: nudge the operator when the
# himmel checkout is behind its upstream.
#
# WHY this exists: himmel updates (hooks, commands, CLAUDE.md) only land via
# git pull — autoUpdate never covers them (see docs/setup/updating.md). Without
# a session-start nudge the operator may run stale code for days without
# noticing. This hook announces the gap once per throttle interval so the cost
# stays low (one git fetch at most every 4 h per machine).
#
# Fail OPEN on everything: no git repo, no upstream, offline, git error, stat
# error, any other unexpected state → exit 0, empty stdout. Never block.
#
# NON-GIT INSTALLS: a tarball / native-package install has no .git
# for the checks above to read, and used to fall out at "no git repo" — silent,
# so the install rotted unannounced. When THIS script's own install root has no
# .git, it compares VERSION against the latest release tag instead (see
# scripts/lib/release-check.sh) using the same cache-then-detached-refresh shape.
# Still fail OPEN — never blocks — but "the check could not run" is NOT allowed to
# look like "up to date": once no check has succeeded for UPDATE_CHECK_STALE
# seconds the nudge says so, with the reason.
#
# Throttle model (mirrors auto-arm-on-cap.sh):
#   - State dir: UPDATE_CHECK_STATE_DIR, else the himmelctl cache dir
#     (HIMMELCTL_CACHE_DIR, default ~/.claude/himmel — the same resolution
#     himmelctl and scripts/uninstall.sh use, so uninstall removes what this
#     writes). NOT /tmp/claude: the non-git "could not check" line
#     below measures from a first-attempt stamp, and a reboot clears /tmp — an
#     offline machine that reboots inside the stale window would never reach it
#     and would stay silent, which is the state this check exists to end. A
#     stamp left in /tmp/claude by an older version is ignored (never read, never
#     deleted): the window simply starts fresh here.
#   - Stamp file: <state-dir>/himmel-update-check-last  (mtime = last check).
#   - Interval: UPDATE_CHECK_INTERVAL seconds (default 14400 = 4 h).
#   - IMPORTANT: stamp is written / touch'd BEFORE the network fetch so a
#     hung git fetch never wedges future checks (operator restarts a session,
#     hung job from the previous run holds the interval open).
#
# Env knobs (all optional):
#   UPDATE_CHECK_DISABLE=1           kill switch of the update check, not of the core.bare warning
#   UPDATE_CHECK_INTERVAL            seconds between checks (default 14400)
#   UPDATE_CHECK_STATE_DIR           state dir override (test seam; default
#                                    $HIMMELCTL_CACHE_DIR or ~/.claude/himmel)
#   UPDATE_CHECK_STALE               non-git only: seconds without a successful release
#                                    check before saying so (default 604800 = 7 days)
#
# Stdout contract (SessionStart):
#   Exit 0 + any stdout → injected as additional context for Claude.
#   Exit non-zero → blocks the session (we never do this; always exit 0).
#
# Bash 3.2 compatible.

# The core.bare warning is no update check: it stands before the off switch and the error trap, so it always speaks.
# Only for the repository this script lies in: this hook also runs in other projects, where a bare clone with worktrees is a choice.
_cb_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
_cb_git() ( unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_CONFIG; git -C "$@" 2>/dev/null )
_cb_common() { _cb_git "$1" rev-parse --path-format=absolute --git-common-dir; }
if [ "$(_cb_git "$_cb_dir" config --local --type=bool --get core.bare)" = true ] &&
    [ "$(_cb_common "$_cb_dir")" = "$(_cb_common "$(dirname "${BASH_SOURCE[0]}")")" ]; then
    _cb_file="$(_cb_common "$_cb_dir")/config"
    printf '<system-reminder>\n'
    printf 'core.bare=true is set on the shared git config (%s). Reads still work but\n' "$_cb_file"
    printf 'writes misbehave in every worktree, and a worktree created while it is set\n'
    printf 'stages mass deletions on its first git add (git status --short then looks\n'
    printf 'like the tree is being wiped). Fix: git config --local --unset core.bare\n'
    printf '(leave extensions.worktreeConfig SET; it is unrelated and load-bearing).\n'
    printf 'If a worktree already shows the bogus deletions, recover with\n'
    printf 'a plain git reset and NEVER the hard form (it destroys real working-tree content).\n'
    printf 'Tell the operator in your first reply.\n'
    printf '</system-reminder>\n'
fi

set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "check-update-available.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

trap 'exit 0' ERR

[ "${UPDATE_CHECK_DISABLE:-0}" = "1" ] && exit 0

STATE_DIR="${UPDATE_CHECK_STATE_DIR:-${HIMMELCTL_CACHE_DIR:-${HOME:-/tmp}/.claude/himmel}}"
check_approvals() {
    if [ -f "$1" ] && [ -r "$1" ]; then
        bash "$1" "$STATE_DIR" || true # swallow-ok: the alarm must never fail a session start; it prints its own "not checked" line
    elif command -v "${HIMMEL_CODEX_BIN:-codex}" >/dev/null 2>&1; then
        printf '<system-reminder>\nWARNING: codex hook approval not checked: the approval check is missing or unreadable. Details: bash scripts/himmel-doctor.sh --only C148\n</system-reminder>\n'
    fi
}
check_approvals "$(dirname "${BASH_SOURCE[0]}")/../codex/hook-trust-alarm.sh"
INTERVAL="${UPDATE_CHECK_INTERVAL:-14400}"
case "$INTERVAL" in ''|*[!0-9]*) INTERVAL=14400 ;; esac
STALE="${UPDATE_CHECK_STALE:-604800}"
case "$STALE" in ''|*[!0-9]*) STALE=604800 ;; esac

STAMP="$STATE_DIR/himmel-update-check-last"

_mtime() {
    local f="$1" t=""
    t=$(stat -c %Y "$f" 2>/dev/null) && printf '%s' "$t" && return
    t=$(stat -f %m "$f" 2>/dev/null) && printf '%s' "$t" && return
    t=$(date -r "$f" +%s 2>/dev/null) && printf '%s' "$t" && return
}

now=$(date +%s 2>/dev/null) || exit 0
if [ -f "$STAMP" ]; then
    last=$(_mtime "$STAMP")
    if [ -n "$last" ] && [ $((now - last)) -lt "$INTERVAL" ]; then
        exit 0
    fi
fi

mkdir -p "$STATE_DIR" 2>/dev/null || true
touch "$STAMP" 2>/dev/null || true

SELF_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd) || SELF_ROOT=""
if [ -n "$SELF_ROOT" ] && [ ! -e "$SELF_ROOT/.git" ]; then
    ROUTE="use the way it was installed: for an Arch package, set the new version and checksum in packaging/aur/PKGBUILD and run makepkg -si there (himmel is not on the AUR yet); for a release tarball, download the next release tarball from the releases page, verify its sha256 checksum and extract it into a fresh directory (or remove $SELF_ROOT first) — extracting over the existing tree keeps files the new release deleted"
    FIRST="$STATE_DIR/himmel-update-check-first"
    CACHE="$STATE_DIR/himmel-latest-release"
    [ -f "$FIRST" ] || touch "$FIRST" 2>/dev/null || true

    # shellcheck source=scripts/lib/release-check.sh disable=SC1091
    if ! { [ -r "$SELF_ROOT/scripts/lib/release-check.sh" ] && . "$SELF_ROOT/scripts/lib/release-check.sh"; } 2>/dev/null; then
        printf '<system-reminder>\nhimmel could not check for updates: %s/scripts/lib/release-check.sh is missing or unreadable (broken install). This install is not a git checkout — %s.\n</system-reminder>\n' "$SELF_ROOT" "$ROUTE"
        exit 0
    fi
    # shellcheck source=scripts/lib/detach.sh disable=SC1091
    . "$SELF_ROOT/scripts/lib/detach.sh" 2>/dev/null || true

    latest=""; cache_ref=""; reason=""
    if [ -s "$CACHE" ]; then
        IFS= read -r latest < "$CACHE" || true
        if [ "$latest" != "none" ] && ! release_tag_parts "$latest" >/dev/null 2>&1; then latest=""; fi
        cache_ref=$(_mtime "$CACHE")
    fi
    first_ref=$(_mtime "$FIRST")
    if [ -f "$CACHE.fail" ] && [ -r "$CACHE.fail" ]; then IFS= read -r reason < "$CACHE.fail" || true; fi

    if command -v detach_run >/dev/null 2>&1; then
        detach_run bash "$SELF_ROOT/scripts/lib/release-check.sh" --refresh "$CACHE"
    fi

    installed=$(release_installed_version "$SELF_ROOT") || installed=""
    if [ -z "$installed" ]; then
        printf '<system-reminder>\nhimmel could not check for updates: no readable VERSION file in %s. This install is not a git checkout — %s.\n</system-reminder>\n' "$SELF_ROOT" "$ROUTE"
        exit 0
    fi

    if [ -n "$latest" ] && [ "$latest" != "none" ] && release_is_older "$installed" "$latest"; then
        cat <<EOF
<system-reminder>
himmel $installed is behind the latest release $latest. This install is not a git checkout, so /himmel-ops:himmel-update cannot pull it — $ROUTE.
(This check won't repeat for another ${INTERVAL}s.)
</system-reminder>
EOF
        exit 0
    fi

    if [ -n "$latest" ]; then ref="$cache_ref"; else ref="$first_ref"; fi
    case "$ref" in ''|*[!0-9]*) exit 0 ;; esac
    age=$((now - ref))
    if [ "$age" -gt "$STALE" ]; then
        case "$reason" in
            no-curl|network|bad-response|http-[0-9][0-9][0-9]) ;;
            *) reason="unknown" ;;
        esac
        cat <<EOF
<system-reminder>
himmel could not check for updates: no successful release check in $((age / 86400)) day(s) (last error: $reason). This install is not a git checkout, so the git-based nudge does not apply — check $HIMMEL_RELEASES_PAGE, or $ROUTE.
(This check won't repeat for another ${INTERVAL}s.)
</system-reminder>
EOF
    fi
    exit 0
fi

ROOT="${CLAUDE_PROJECT_DIR:-}"
if [ -z "$ROOT" ]; then
    ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
fi
[ -d "$ROOT/.git" ] || exit 0

CHAN=""; CHAN_ERR=""; CHAN_TAG=""
chan_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/update-channel.sh"
# shellcheck source=scripts/lib/update-channel.sh disable=SC1091
if { [ -r "$chan_lib" ] && . "$chan_lib"; } 2>/dev/null; then
    chan_rc=0
    CHAN=$(_resolve_update_channel 2>&1) || chan_rc=$?
    if [ "$chan_rc" -eq 2 ]; then CHAN_ERR="$CHAN"; CHAN=""
    elif [ "$chan_rc" -ne 0 ]; then CHAN=""
    fi
fi
if [ -n "$CHAN" ]; then
    chan_names=$(git -C "$ROOT" for-each-ref --format='%(refname)' refs/himmel-update/tags 2>/dev/null | sed 's|^refs/himmel-update/tags/||') || chan_names=""  # swallow-ok: no private tags yet reads as no release; this hook fails open
    CHAN_TAG=$(_channel_best_tag "$CHAN" "$chan_names") || CHAN_TAG=""
    chan_behind=0
    if [ -n "$CHAN_TAG" ]; then
        tag_commit=$(git -C "$ROOT" rev-parse --verify --quiet "refs/himmel-update/tags/$CHAN_TAG^{commit}" 2>/dev/null) || tag_commit=""  # swallow-ok: an unresolvable tag reads as silent; this hook fails open
        head_commit=$(git -C "$ROOT" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null) || head_commit=""  # swallow-ok: an unborn HEAD reads as silent; this hook fails open
        if [ -n "$tag_commit" ] && [ -n "$head_commit" ] && [ "$tag_commit" != "$head_commit" ] \
            && git -C "$ROOT" merge-base --is-ancestor "$head_commit" "$tag_commit" 2>/dev/null; then
            chan_behind=1
        fi
    fi
fi

upstream=$(git -C "$ROOT" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || upstream=""
behind=""
if [ -n "$upstream" ]; then
    behind=$(git -C "$ROOT" rev-list --count "HEAD..$upstream" 2>/dev/null) || behind=""
fi

# shellcheck source=scripts/lib/detach.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/detach.sh" 2>/dev/null || true
if command -v detach_run >/dev/null 2>&1; then
    detach_run env GIT_TERMINAL_PROMPT=0 \
        git -C "$ROOT" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 \
        fetch --quiet origin
    if [ -n "$CHAN" ]; then
        detach_run env GIT_TERMINAL_PROMPT=0 \
            git -C "$ROOT" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 \
            fetch --quiet --prune origin '+refs/tags/v*:refs/himmel-update/tags/v*'
    fi
fi

if [ -n "$CHAN_ERR" ]; then
    chan_why=$(printf '%s\n' "$CHAN_ERR" | sed -n '1s/^update: //p' | tr -d '<>`' | cut -c1-200)
    cat <<EOF
<system-reminder>
himmel update channel is unreadable (${chan_why:-unknown reason}); /himmel-ops:himmel-update will refuse until it is fixed.
(This check won't repeat for another ${INTERVAL}s.)
</system-reminder>
EOF
    exit 0
fi
if [ -n "$CHAN" ]; then
    if [ "$chan_behind" -eq 1 ]; then
        cat <<EOF
<system-reminder>
himmel is behind the $CHAN release $CHAN_TAG. Run /himmel-ops:himmel-update to switch to it.
(This check won't repeat for another ${INTERVAL}s.)
</system-reminder>
EOF
    fi
    exit 0
fi
[ -n "$behind" ] || exit 0
case "$behind" in ''|*[!0-9]*) exit 0 ;; esac
[ "$behind" -gt 0 ] || exit 0

cat <<EOF
<system-reminder>
himmel is $behind commit(s) behind $upstream. Run /himmel-ops:himmel-update to pull the latest fixes and hooks.
(This check won't repeat for another ${INTERVAL}s.)
</system-reminder>
EOF

exit 0
