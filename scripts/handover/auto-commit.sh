#!/usr/bin/env bash
# handover/auto-commit — auto-branch + commit + push handover mutations.
#
# v2 replaces the v1 direct-main path
# with a per-ticket feature-branch flow. Every mutation creates or
# reuses `<branch_prefix><TICKET>-<slug>` in the handover repo,
# commits there, and auto-pushes for resilience.
#
# - Mode B (external HANDOVER_DIR pointing at a separate git repo) only.
#   Mode A (inline <repo>/handovers/ on the himmel feature branch) is
#   REFUSED — auto-committing there would conflict with the operator's
#   in-progress feature work and might land handover noise in a feature PR.
# - Stage tracked + untracked *.md files under the resolved root, commit
#   on the per-ticket branch, push immediately.
# - Branch prefix sourced from `~/.claude/handover/registry.json` per-repo
#   (`branch_prefix` field; default `handover/`). Falls
#   back to `handover/` if the registry is missing, malformed, or has
#   no entry for the resolved handover repo.
# - Ticket extraction: regex `[A-Z][A-Z0-9]+-[0-9]+` against the message.
#   First match wins. No Jira API call — keeps the script offline-friendly.
# - Slug source: the commit message with the ticket token removed,
#   lowercased, non-alnum → `-`, trimmed + capped at 30 chars.
# - Untagged messages (no ticket detected) → `handover/session-YYYY-MM-DD`
#   (UTC). Reuse-friendly within a single calendar day.
# - HANDOVER_DIRECT_MAIN=1 → restore v1 direct-on-current-branch behavior.
#   Kept as a feature flag until the v2 branching path is fully validated.
#
# Exit codes:
#   0  committed (or no changes — nothing to do)
#   1  usage / input error
#   2  required tool missing or environment unusable
#   3  Mode A (inline) — refused; nothing committed
#   4  commit failed (git error)
#   5  push failed (commit landed locally, push didn't)
#   6  branch create/checkout failed
#   7  single-writer repo parked off its default branch — refused
#   8  worker-split refused — this commit would add a SECOND never-committed
#      numbered handover file for the same worker series.
#      Override: HANDOVER_WORKER_SPLIT_OK=1.
#
# .single-writer marker at the handover repo root → commit
# directly on the default branch (no per-ticket branch, no PR), the same
# path as HANDOVER_DIRECT_MAIN. Refuses (exit 7) if the repo is parked on a
# non-default branch rather than entangle handover state onto a feature branch.
#
# Worker-split guard: refuses (exit 8) when the staged *.md
# additions include TWO never-committed files sharing the same session stem
# (e.g. "foo-25.md" + "foo-26.md", or "foo.md" + "foo-2.md") — the shape
# that orphaned session-25's STATE behind session-26's ORDERS. Keyed on the
# normalized parent directory plus FULL stem, so same-named series in parallel
# ticket directories do not collide. Renames/deletions are excluded by the
# index's diff-filter=A. HANDOVER_WORKER_SPLIT_OK=1 overrides for a genuinely
# deliberate two-file worker.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2

MESSAGE=""
DO_PUSH=1
NO_PUSH=0
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage: auto-commit.sh <message> [--no-push] [--dry-run]
       auto-commit.sh --message "<text>" [--no-push] [--dry-run]

Auto-stages and commits *.md changes in the resolved handover root
(per scripts/lib/handover-path.sh). Mode B (external HANDOVER_DIR) only;
refuses on Mode A (inline) to avoid clobbering the feature branch.

Branched path (default): switches to
`<branch_prefix><TICKET>-<slug>` (idempotent reuse), commits, and pushes.
Untagged messages fall back to `<branch_prefix>session-YYYY-MM-DD`.

Required:
  <message>         Commit subject as the first positional arg, OR
  --message <text>  via explicit flag. Either way it's prefixed "handover: ".

Optional:
  --no-push         Skip auto-push (useful for tests / offline).
  --push            (Legacy flag, no-op — kept for backward compat.)
  --dry-run         Show the plan, touch nothing.

Environment:
  HANDOVER_DIR              External handover repo root (required for Mode B).
  HANDOVER_DIRECT_MAIN=1    Skip branching; commit on the current branch
                            (v1 behavior). Default opt-out kept until the
                            branched path is fully validated.
  HANDOVER_WORKER_SPLIT_OK=1   Override the worker-split guard
                            (exit 8): allow committing two never-committed
                            numbered files for the same series in one commit.

A `.single-writer` marker at the handover repo root forces direct-on-default-
branch commits (no branch, no PR) and refuses (exit 7) if the repo is parked
on a non-default branch.

The positional form lets the /handover-commit slash command pass
$ARGUMENTS unquoted (so trailing --no-push / --dry-run still parse as
flags, not as part of the message).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --message)  MESSAGE="${2:-}"; shift 2 ;;
        --push)     DO_PUSH=1; shift ;;
        --no-push)  NO_PUSH=1; shift ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        --)         shift; while [ $# -gt 0 ]; do
                        if [ -z "$MESSAGE" ]; then MESSAGE="$1"; else MESSAGE="$MESSAGE $1"; fi
                        shift
                    done ;;
        -*)         echo "ERR auto-commit: unknown flag: $1" >&2; usage >&2; exit 1 ;;
        *)
                    if [ -z "$MESSAGE" ]; then MESSAGE="$1"; else MESSAGE="$MESSAGE $1"; fi
                    shift
                    ;;
    esac
done

if [ "$NO_PUSH" -eq 1 ]; then DO_PUSH=0; fi

if [ -z "$MESSAGE" ]; then
    echo "ERR auto-commit: commit message is required (positional or --message)" >&2
    usage >&2
    exit 1
fi

if ! command -v git >/dev/null 2>&1; then
    echo "ERR auto-commit: required tool 'git' not on PATH" >&2
    exit 2
fi

mode=$(handover_mode)
if [ "$mode" != "B" ]; then
    cat >&2 <<EOF
ERR auto-commit: Mode A (inline handovers in <repo>/handovers/) is not
supported by this MVP. Auto-committing there would land handover noise
on your active himmel feature branch and risk leaking into a feature PR.

To use auto-commit:
  1. Keep handover state in a separate repo (run /handover-setup to choose
     the location — it writes HANDOVER_DIR to .env).
  2. export HANDOVER_DIR=/abs/path/to/that/repo/handovers in the shell that
     launches Claude Code (or set it in .env; scripts/lib/load-dotenv.sh
     loads it).
  3. Re-run.

For context on the deferred-branching design, see
scripts/lib/handover-path.sh (the handover root resolver).
EOF
    exit 3
fi

if ! root=$(handover_root_ensure); then
    exit 2
fi

if ! handover_repo=$(git -C "$root" rev-parse --show-toplevel 2>&1); then
    echo "ERR auto-commit: handover root is not inside a git repo:" >&2
    echo "    root=$root" >&2
    echo "    git: $handover_repo" >&2
    exit 2
fi

himmel_repo=$(git rev-parse --show-toplevel)
# shellcheck disable=SC2329  # used after definition below for handover_repo + root canonicalisation
canon() {
    local p="$1"
    p=$(canon_path "$p" 2>/dev/null || printf '%s' "$p")
    printf '%s\n' "$p"
}
handover_canon=$(canon "$handover_repo")
himmel_canon=$(canon "$himmel_repo")
case "$OSTYPE" in
    darwin*)
        handover_canon=$(printf '%s' "$handover_canon" | tr '[:upper:]' '[:lower:]')
        himmel_canon=$(printf '%s' "$himmel_canon" | tr '[:upper:]' '[:lower:]')
        ;;
esac
if [ "$handover_canon" = "$himmel_canon" ]; then
    echo "ERR auto-commit: HANDOVER_DIR resolved inside the himmel repo ($handover_repo)." >&2
    echo "    Refusing — Mode B must point at a SEPARATE repo." >&2
    exit 3
fi

root=$(canon "$root")
handover_repo=$(canon "$handover_repo")

case "$root" in
    "$handover_repo")        rel_root="." ;;
    "$handover_repo"/*)      rel_root="${root#"${handover_repo}"/}" ;;
    *)                       rel_root="" ;;
esac
if [ -z "$rel_root" ]; then
    echo "ERR auto-commit: handover root '$root' is not under handover repo '$handover_repo'" >&2
    exit 2
fi

_lookup_branch_prefix() {
    local repo="$1"
    local registry="$HOME/.claude/handover/registry.json"
    local default_prefix="handover/"
    if [ ! -f "$registry" ] || ! command -v jq >/dev/null 2>&1; then
        printf '%s' "$default_prefix"
        return
    fi
    local target
    target=$(canon "$repo" | tr '[:upper:]' '[:lower:]')
    local found
    found=$(jq -r --arg t "$target" '
        .repos // {} | to_entries[] |
        select(((.value.path // "") | ascii_downcase) == $t) |
        .value.branch_prefix // "handover/"' "$registry" 2>/dev/null | head -1)
    if [ -n "$found" ]; then
        printf '%s' "$found"
    else
        printf '%s' "$default_prefix"
    fi
}

_compute_branch_name() {
    local msg="$1" prefix="$2"
    local ticket="" rest="" slug=""
    if [[ "$msg" =~ ([A-Z][A-Z0-9]+-[0-9]+) ]]; then
        ticket="${BASH_REMATCH[1]}"
        rest="${msg//${ticket}/}"
    else
        rest="$msg"
    fi
    slug=$(printf '%s' "$rest" \
        | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//' \
        | cut -c1-30 \
        | sed -E 's/-+$//')
    if [ -z "$ticket" ]; then
        printf '%ssession-%s' "$prefix" "$(date -u +%Y-%m-%d)"
        return
    fi
    if [ -z "$slug" ]; then
        printf '%s%s' "$prefix" "$ticket"
    else
        printf '%s%s-%s' "$prefix" "$ticket" "$slug"
    fi
}

_switch_to_branch() {
    local repo="$1" target="$2" tmpfile
    tmpfile="/tmp/auto-commit.branch.err.$$"
    local current
    current=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
    if [ "$current" = "$target" ]; then
        return 0
    fi
    if git -C "$repo" show-ref --verify --quiet "refs/heads/$target"; then
        if ! git -C "$repo" checkout "$target" 2>"$tmpfile"; then
            echo "ERR auto-commit: failed to checkout existing branch $target:" >&2
            cat "$tmpfile" >&2
            rm -f "$tmpfile"
            exit 6
        fi
    elif git -C "$repo" ls-remote --exit-code --heads origin "$target" >/dev/null 2>&1; then
        git -C "$repo" fetch -q origin "$target" 2>/dev/null || true
        if ! git -C "$repo" checkout -b "$target" --track "origin/$target" 2>"$tmpfile"; then
            echo "ERR auto-commit: failed to checkout remote branch $target:" >&2
            cat "$tmpfile" >&2
            rm -f "$tmpfile"
            exit 6
        fi
    else
        if ! git -C "$repo" checkout -b "$target" 2>"$tmpfile"; then
            echo "ERR auto-commit: failed to create branch $target:" >&2
            cat "$tmpfile" >&2
            rm -f "$tmpfile"
            exit 6
        fi
    fi
    rm -f "$tmpfile"
    return 0
}

_default_branch() {
    git -C "$1" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null \
        | sed 's@^origin/@@' || true
}

direct_reason=""
sw_parked=0
if [ "${HANDOVER_DIRECT_MAIN:-0}" = "1" ]; then
    target_branch=""
    direct_reason="HANDOVER_DIRECT_MAIN"
elif [ -f "$handover_repo/.single-writer" ]; then
    target_branch=""
    direct_reason=".single-writer"
    sw_default=$(_default_branch "$handover_repo")
    sw_current=$(git -C "$handover_repo" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
    if [ -n "$sw_default" ] && [ "$sw_current" != "$sw_default" ]; then
        sw_parked=1
    elif [ -z "$sw_default" ]; then
        echo "WARN auto-commit: .single-writer repo but could not resolve origin/HEAD — committing on current branch '$sw_current' (run: git -C '$handover_repo' remote set-head origin -a)" >&2
    fi
else
    branch_prefix=$(_lookup_branch_prefix "$handover_repo")
    target_branch=$(_compute_branch_name "$MESSAGE" "$branch_prefix")
fi

_hp_collect_or_die() {
    local _cb="$1" _hp_tmp
    shift
    _hp_tmp=$(mktemp) || { echo "ERR auto-commit: could not create temp file for git read" >&2; exit 1; }
    if ! git -C "$handover_repo" "$@" -z -- "$rel_root" > "$_hp_tmp"; then
        rm -f "$_hp_tmp"
        echo "ERR auto-commit: could not read git output (git $*)" >&2
        exit 1
    fi
    while IFS= read -r -d '' f; do
        "$_cb" "$f"
    done < "$_hp_tmp"
    rm -f "$_hp_tmp"
}

mdchange_paths=()
# shellcheck disable=SC2329,SC2317  # invoked indirectly via _hp_collect_or_die's "$_cb" "$f"
_collect_mdchange_path() {
    case "$1" in
        *.md) mdchange_paths[${#mdchange_paths[@]}]="$1" ;;
    esac
}
_hp_collect_or_die _collect_mdchange_path diff --name-only
_hp_collect_or_die _collect_mdchange_path diff --cached --name-only
_hp_collect_or_die _collect_mdchange_path ls-files --others --exclude-standard
if [ "${#mdchange_paths[@]}" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    echo "auto-commit: no *.md changes to commit — nothing to do."
    exit 0
fi

worker_split_keys=()
worker_split_paths=()
worker_split_dupe_keys=()
worker_split_found=0

_worker_split_reset() {
    worker_split_keys=()
    worker_split_paths=()
    worker_split_dupe_keys=()
    worker_split_found=0
}

# shellcheck disable=SC2329,SC2317  # invoked indirectly via _hp_collect_or_die's "$_cb" "$f"
_worker_split_add_path() {
    local f="$1" base parent key i j
    case "$f" in
        *.md) ;;
        *) return 0 ;;
    esac
    base="${f##*/}"
    _hp_session_stem_num "$base" || return 0
    if [ "$f" = "$base" ]; then
        parent="."
    else
        parent="${f%/*}"
    fi
    key="${parent}/${_HP_STEM}"

    i=0
    while [ "$i" -lt "${#worker_split_keys[@]}" ]; do
        if [ "${worker_split_keys[$i]}" = "$key" ]; then
            worker_split_found=1
            j=0
            while [ "$j" -lt "${#worker_split_dupe_keys[@]}" ]; do
                [ "${worker_split_dupe_keys[$j]}" = "$key" ] && break
                j=$(( j + 1 ))
            done
            if [ "$j" -eq "${#worker_split_dupe_keys[@]}" ]; then
                worker_split_dupe_keys[${#worker_split_dupe_keys[@]}]="$key"
            fi
            break
        fi
        i=$(( i + 1 ))
    done
    worker_split_keys[${#worker_split_keys[@]}]="$key"
    worker_split_paths[${#worker_split_paths[@]}]="$f"
}

_worker_split_print() {
    local key i
    for key in "${worker_split_dupe_keys[@]}"; do
        printf "    series '%s':\n" "$key"
        i=0
        while [ "$i" -lt "${#worker_split_keys[@]}" ]; do
            if [ "${worker_split_keys[$i]}" = "$key" ]; then
                printf '      - %q\n' "${worker_split_paths[$i]}"
            fi
            i=$(( i + 1 ))
        done
    done
}

_worker_split_unstage_all() {
    if ! git -C "$handover_repo" reset HEAD -- "$rel_root" >/dev/null 2>&1; then
        echo "WARN auto-commit: could not unstage '$rel_root' after the worker-split refusal -- check 'git status' before committing anything else here." >&2
    fi
}

if [ "${HANDOVER_WORKER_SPLIT_OK:-}" != "1" ] && [ "$DRY_RUN" -eq 1 ]; then
    _hp_collect_or_die _worker_split_add_path diff --cached --name-only --diff-filter=A
    _hp_collect_or_die _worker_split_add_path ls-files --others --exclude-standard
fi

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY auto-commit: mode=B root=$root repo=$handover_repo"
    if [ "$worker_split_found" -eq 1 ]; then
        echo "DRY auto-commit: would REFUSE (exit 8): second never-committed handover file for the same worker series:"
        _worker_split_print
        echo "DRY auto-commit: override with HANDOVER_WORKER_SPLIT_OK=1 if this is a deliberate two-file worker"
        exit 0
    fi
    if [ "$sw_parked" -eq 1 ]; then
        echo "DRY auto-commit: would REFUSE (exit 7): single-writer repo on non-default branch '$sw_current' — checkout '$sw_default' first"
        exit 0
    fi
    if [ -n "$target_branch" ]; then
        echo "DRY auto-commit: would switch to branch '$target_branch' (prefix='$branch_prefix')"
    else
        echo "DRY auto-commit: ${direct_reason} — would commit on current branch"
    fi
    echo "DRY auto-commit: would stage *.md under $root (rel: $rel_root)"
    if [ "${#mdchange_paths[@]}" -eq 0 ]; then
        echo "DRY auto-commit: no *.md changes to commit"
    else
        for _line in "${mdchange_paths[@]}"; do printf '  %q\n' "$_line"; done
    fi
    echo "DRY auto-commit: would commit with message: 'handover: ${MESSAGE}'"
    if [ "$DO_PUSH" -eq 1 ]; then
        if [ -n "$target_branch" ]; then
            echo "DRY auto-commit: would push origin $target_branch"
        else
            echo "DRY auto-commit: would push to origin"
        fi
    fi
    exit 0
fi

if [ "$sw_parked" -eq 1 ]; then
    echo "ERR auto-commit: single-writer repo '$handover_repo' is on '$sw_current', not the default branch '$sw_default'." >&2
    echo "    Handover state must land on '$sw_default'. Run: git -C '$handover_repo' checkout $sw_default" >&2
    exit 7
fi

if [ -n "$target_branch" ]; then
    _switch_to_branch "$handover_repo" "$target_branch"
fi

git -C "$handover_repo" add -A -- "$rel_root"

_non_md_found=0
# shellcheck disable=SC2329,SC2317  # invoked indirectly via _hp_collect_or_die's "$_cb" "$f"
_unstage_if_non_md() {
    case "$1" in
        *.md) return 0 ;;
    esac
    if [ "$_non_md_found" -eq 0 ]; then
        echo "auto-commit: dropping non-md files from staged set:" >&2
        _non_md_found=1
    fi
    echo "  $1" >&2
    git -C "$handover_repo" reset HEAD -- "$1" >/dev/null
}
_hp_collect_or_die _unstage_if_non_md diff --cached --name-only

if [ "${HANDOVER_WORKER_SPLIT_OK:-}" != "1" ]; then
    _worker_split_reset
    _hp_collect_or_die _worker_split_add_path diff --cached --name-only --diff-filter=A
    if [ "$worker_split_found" -eq 1 ]; then
        echo "ERR auto-commit: refusing — this commit would create a SECOND handover file for the same worker:" >&2
        _worker_split_print >&2
        echo "    One worker writes ONE file (state first, then orders, in the SAME doc)." >&2
        echo "    If these genuinely are two separate workers' work, commit them separately." >&2
        echo "    Override (rare, deliberate two-file worker): HANDOVER_WORKER_SPLIT_OK=1" >&2
        _worker_split_unstage_all
        exit 8
    fi
fi

if git -C "$handover_repo" diff --cached --quiet; then
    echo "auto-commit: no *.md changes to commit — nothing to do."
    exit 0
fi

if ! git -C "$handover_repo" commit -m "handover: ${MESSAGE}" 2>/tmp/auto-commit.err.$$; then
    echo "ERR auto-commit: git commit failed:" >&2
    cat /tmp/auto-commit.err.$$ >&2
    rm -f /tmp/auto-commit.err.$$
    exit 4
fi
rm -f /tmp/auto-commit.err.$$

new_sha=$(git -C "$handover_repo" rev-parse --short HEAD)
if [ -n "$target_branch" ]; then
    echo "auto-commit: committed ${new_sha} on ${target_branch} (handover: ${MESSAGE})"
else
    echo "auto-commit: committed ${new_sha} (handover: ${MESSAGE})"
fi

if [ "$DO_PUSH" -eq 1 ]; then
    if [ -n "$target_branch" ]; then
        push_args=(-u origin "$target_branch")
    else
        push_args=()
    fi
    if ! git -C "$handover_repo" push "${push_args[@]}" 2>/tmp/auto-commit.err.$$; then
        echo "ERR auto-commit: git push failed (commit ${new_sha} is local-only):" >&2
        cat /tmp/auto-commit.err.$$ >&2
        rm -f /tmp/auto-commit.err.$$
        exit 5
    fi
    rm -f /tmp/auto-commit.err.$$
    pr_open_script="$SCRIPT_DIR/pr-open.sh"
    if [ -n "$target_branch" ] \
        && [ "${HANDOVER_PR_AUTO:-1}" != "0" ] \
        && [ -f "$pr_open_script" ]; then
        ( cd "$handover_repo" && bash "$pr_open_script" 2>&1 ) | sed 's/^/auto-commit (pr-open): /' || true
    fi
    echo "auto-commit: pushed."
fi
exit 0
