#!/usr/bin/env bash
# dedupe-plugin-installs.sh — list (default) or remove (--apply) every
# local- and project-scope install of one plugin, leaving the user-scope entry.
#
#   dedupe-plugin-installs.sh [--plugin <id@marketplace>] [--apply]
#
# Default plugin: atlassian@claude-plugins-official (Jira is CLI-first, so the MCP
# plugin should not load). Dry-run unless --apply. Each removal is
# `claude plugin uninstall <id> --scope <scope> --keep-data` run from the install's projectPath,
# because a local/project uninstall acts on the project of the cwd. An entry whose
# projectPath no longer exists cannot be removed that way (claude answers "installed
# in user scope, not project"), so --apply deletes it from installed_plugins.json
# itself (a dry run lists it as "would remove (gone path)"): only entries of the chosen
# plugin with scope local/project and a missing projectPath, after a timestamped backup
# beside the file, written atomically (prim.sh atomic_write). The same direct edit removes
# an entry for the primary checkout (its .git is a directory), for a path where git tracks
# .claude/settings.json or .claude/settings.local.json, or for a path inside a checkout whose
# git cannot be read (a dry run lists them as "would remove (primary checkout)", "(tracked
# settings)" or "(git unreadable)"): the CLI's project uninstall rewrites those files, so it
# is never run for them. This script never creates a
# directory. With no installed_plugins.json to edit, such an entry is reported STALE and
# skipped (exit 0). A path counts as gone only when nothing exists there and its nearest
# existing ancestor can be searched: an entry under a directory this user cannot enter
# is kept.
#
#   dedupe-plugin-installs.sh --prune-gone [--list-file <path>] [--apply]
# is the one-time cleanup for every plugin at once: it never calls claude and edits the
# record only. Dry run (default) prints the gone-path count per plugin and, with
# --list-file, writes one id/scope/path line per entry; --apply drops exactly those entries
# (timestamped backup, atomic write). User-scope, live-path and primary-checkout entries stay.
#
# Test seams: HIMMEL_CLAUDE_BIN (the claude executable) and HIMMEL_INSTALLED_PLUGINS_JSON
# (default ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/installed_plugins.json). Needs jq.
# Live ~/.claude is touched only by --apply: from the operator's shell, or from himmel-update.sh (--prune-worktrees --marketplace himmel).

set -uo pipefail

PLUGIN='atlassian@claude-plugins-official'
APPLY=0
PRUNE_GONE=0
PRUNE_WT=0
LIST_FILE=""
PLUGIN_GIVEN=0
MARKETPLACE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --apply) APPLY=1 ;;
        --marketplace) [ $# -ge 2 ] || { echo "dedupe-plugin-installs: --marketplace needs a name" >&2; exit 2; }; MARKETPLACE="$2"; shift ;;
        --prune-gone) PRUNE_GONE=1 ;;
        --prune-worktrees) PRUNE_GONE=1; PRUNE_WT=1 ;;
        --list-file) [ $# -ge 2 ] || { echo "dedupe-plugin-installs: --list-file needs a path" >&2; exit 2; }; LIST_FILE="$2"; shift ;;
        --plugin) [ $# -ge 2 ] || { echo "dedupe-plugin-installs: --plugin needs an id" >&2; exit 2; }; PLUGIN="$2"; PLUGIN_GIVEN=1; shift ;;
        -h|--help) sed -n '2,34p' "$0"; echo "  dedupe-plugin-installs.sh --prune-worktrees [--list-file <path>] [--apply]: --prune-gone plus the project/local entries of a linked worktree whose plugin keeps a user-scope install"; exit 0 ;;
        *) echo "dedupe-plugin-installs: unknown argument '$1'" >&2; exit 2 ;;
    esac
    shift
done
if [ "$PRUNE_GONE" -eq 1 ] && [ "$PLUGIN_GIVEN" -eq 1 ]; then echo "dedupe-plugin-installs: --prune-gone and --prune-worktrees cover every plugin; drop --plugin" >&2; exit 2; fi
if [ "$PRUNE_GONE" -eq 0 ] && [ -n "$LIST_FILE" ]; then echo "dedupe-plugin-installs: --list-file belongs to --prune-gone and --prune-worktrees" >&2; exit 2; fi
if [ "$PRUNE_GONE" -eq 0 ] && [ -n "$MARKETPLACE" ]; then echo "dedupe-plugin-installs: --marketplace belongs to --prune-gone and --prune-worktrees" >&2; exit 2; fi

command -v jq >/dev/null 2>&1 || { echo "dedupe-plugin-installs: jq is required" >&2; exit 2; }
# shellcheck source=../lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" || { echo "dedupe-plugin-installs: cannot load scripts/lib/prim.sh" >&2; exit 2; }
BIN="${HIMMEL_CLAUDE_BIN:-claude}"
IPJSON="${HIMMEL_INSTALLED_PLUGINS_JSON:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json}"

in_git_tree() {
    local d
    d="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
    while [ "$d" != "/" ] && [ "$d" != "." ]; do
        [ ! -e "$d/.git" ] || return 0
        d="$(dirname "$d")"
    done
    return 1
}

edit_reason() {
    local tracked rc
    if [ -d "$1/.git" ]; then echo "primary checkout"; return 0; fi
    tracked="$(git -C "$1" ls-files -- .claude/settings.json .claude/settings.local.json 2>/dev/null)"; rc=$?
    if [ -n "$tracked" ]; then echo "tracked settings"; return 0; fi
    if [ "$rc" -ne 0 ] && in_git_tree "$1"; then echo "git unreadable"; return 0; fi
    return 1
}

path_gone() {
    local p="$1"
    if [ -e "$p" ] || [ -L "$p" ]; then return 1; fi
    p="$(dirname "$p")"
    while [ "$p" != "/" ] && [ "$p" != "." ]; do
        if [ -d "$p" ]; then [ -x "$p" ] && return 0; return 1; fi
        if [ -L "$p" ]; then return 1; fi
        p="$(dirname "$p")"
    done
    return 0
}

one_line() {
    local r sz LC_ALL=C
    # read-sink-ok: only a worktree's own .git or admin gitdir file is read here, parsed as one line and never executed
    { r="$(cat -- "$1" 2>/dev/null && printf x)" || return 1; } 2>/dev/null
    r="${r%x}"
    sz="$(wc -c < "$1" 2>/dev/null)" || return 1
    sz="${sz//[[:space:]]/}"
    case "$sz" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#r}" -eq "$sz" ] || return 1
    r="${r%$'\n'}"; r="${r%$'\r'}"
    case "$r" in *$'\n'*) return 1 ;; esac
    printf '%s' "$r"
}

is_linked_worktree() {
    local g d bl raw
    [ -f "$1/.git" ] && [ ! -L "$1/.git" ] || return 1
    d="$(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P)" || return 1
    raw="$(one_line "$1/.git")" || return 1
    case "$raw" in 'gitdir: '?*) g="${raw#gitdir: }" ;; *) return 1 ;; esac
    case "$g" in
        /*) g="$(CDPATH='' cd -P -- "$g" 2>/dev/null && pwd -P)" || return 1 ;;
        *) g="$(CDPATH='' cd -P -- "$1" 2>/dev/null && CDPATH='' cd -P -- "$g" 2>/dev/null && pwd -P)" || return 1 ;;
    esac
    case "$g" in /*/worktrees/*) ;; *) return 1 ;; esac
    case "${g##*/worktrees/}" in ''|*/*) return 1 ;; esac
    [ -f "$g/gitdir" ] && [ ! -L "$g/gitdir" ] && [ -f "$g/commondir" ] || return 1
    bl="$(one_line "$g/gitdir")" || return 1
    case "$bl" in /*) ;; *) bl="$g/$bl" ;; esac
    case "$bl" in */.git) ;; *) return 1 ;; esac
    [ "$bl" -ef "$d/.git" ] && [ "$(CDPATH='' cd -P -- "${bl%/.git}" 2>/dev/null && pwd -P)" = "$d" ]
}

trim_backups() {
    local f n i kept=10 baks
    baks=("$IPJSON".bak-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-*)
    n="${#baks[@]}"
    [ -e "${baks[0]}" ] && [ "$n" -gt "$kept" ] || return 0
    for ((i = 0; i < n - kept; i++)); do
        f="${baks[$i]}"
        rm -f -- "$f"
    done
}

if [ "$PRUNE_GONE" -eq 1 ]; then
    WORD=gone; KIND=gone-path; KEEP=live-path
    [ "$PRUNE_WT" -eq 0 ] || { WORD=prunable; KIND="gone-path or redundant-worktree"; KEEP="plain live-path"; }
    if [ -n "$LIST_FILE" ] && [ "$LIST_FILE" -ef "$IPJSON" ]; then echo "dedupe-plugin-installs: --list-file is the plugin record itself" >&2; exit 2; fi
    if [ ! -f "$IPJSON" ]; then echo "dedupe-plugin-installs: no $IPJSON: nothing to prune"; exit 0; fi
    sum0="$(cksum < "$IPJSON")"
    all_tsv="$(jq -r --arg mp "$MARKETPLACE" '
        if (.plugins | type) != "object" then error("no plugins object") else . end
        | .plugins | to_entries[] | select($mp == "" or (.key | endswith("@" + $mp))) | .key as $id | .value[]
        | select((.scope == "project" or .scope == "local") and ((.projectPath // "") != ""))
        | [$id, .scope, .projectPath] | @tsv' "$IPJSON")" || { echo "dedupe-plugin-installs: cannot read the plugins in $IPJSON" >&2; exit 1; }
    user_ids=""
    if [ "$PRUNE_WT" -eq 1 ]; then
        user_ids="$(jq -r '.plugins | to_entries[] | select(any(.value[]; .scope == "user")) | .key' "$IPJSON")" || { echo "dedupe-plugin-installs: cannot read the plugins in $IPJSON" >&2; exit 1; }
        user_ids=$'\n'"$user_ids"$'\n'
    fi
    gone_tsv=""
    while IFS=$'\t' read -r id scope ppath; do
        [ -n "$id" ] || continue
        ppath="${ppath//\\\\/\\}"
        case "$ppath" in /*) ;; *) continue ;; esac
        if path_gone "$ppath"; then
            gone_tsv="${gone_tsv}${id}"$'\t'"${scope}"$'\t'"${ppath}"$'\tgone\n'
        elif [ "$PRUNE_WT" -eq 1 ] && [[ "$user_ids" == *$'\n'"$id"$'\n'* ]] && is_linked_worktree "$ppath"; then
            gone_tsv="${gone_tsv}${id}"$'\t'"${scope}"$'\t'"${ppath}"$'\tlinked-worktree\n'
        fi
    done <<< "$all_tsv"
    [ -z "$LIST_FILE" ] || printf '%s' "$gone_tsv" > "$LIST_FILE" || { echo "dedupe-plugin-installs: cannot write $LIST_FILE" >&2; exit 1; }
    total_n=0
    gone_n=0
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        m="$(printf '%s\n' "$all_tsv" | awk -F'\t' -v id="$id" '$1 == id' | wc -l | tr -d ' ')"
        g="$(printf '%s' "$gone_tsv" | awk -F'\t' -v id="$id" '$1 == id' | wc -l | tr -d ' ')"
        total_n=$((total_n + m)); gone_n=$((gone_n + g))
        [ "$g" -eq 0 ] || printf '%-40s %s %s of %s project/local entries\n' "$id" "$WORD" "$g" "$m"
    done <<< "$(printf '%s\n' "$all_tsv" | cut -f1 | sort -u)"
    if [ "$gone_n" -eq 0 ]; then echo "nothing to prune: no project/local entry is $WORD ($total_n checked)"; exit 0; fi
    if [ "$APPLY" -eq 0 ]; then
        echo "dry-run: would prune $gone_n $KIND entr$([ "$gone_n" -eq 1 ] && echo y || echo ies) of $total_n project/local entries; re-run with --apply (user-scope, $KEEP and primary-checkout entries stay)"
        exit 0
    fi
    gone_file="$(mktemp "$IPJSON.gone.XXXXXX")" || { echo "dedupe-plugin-installs: cannot make a scratch file" >&2; exit 1; }
    if ! printf '%s' "$gone_tsv" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {key: (.[0] + "\t" + .[1] + "\t" + .[2]), value: true}) | from_entries' > "$gone_file" || [ ! -s "$gone_file" ]; then
        rm -f "$gone_file"
        echo "dedupe-plugin-installs: could not build the deletion list; the plugin record was not changed" >&2
        exit 1
    fi
    bak="$IPJSON.bak-$(date +%Y%m%d-%H%M%S)-$$"
    if cp -p "$IPJSON" "$bak" \
       && new_json="$(jq --slurpfile gone "$gone_file" '
            .plugins |= with_entries(.key as $id | (.value | length) as $n | .value |= map(select(
                . as $e | ($gone[0][$id + "\t" + ($e.scope // "") + "\t" + ($e.projectPath // "")] // false) | not))
                | select($n == 0 or (.value | length) > 0))' "$IPJSON")" \
       && [ -n "$new_json" ] && [ "$(cksum < "$IPJSON")" = "$sum0" ] && printf '%s\n' "$new_json" | atomic_write "$IPJSON"; then
        rm -f "$gone_file"
        trim_backups
        echo "applied: pruned $gone_n $KIND entr$([ "$gone_n" -eq 1 ] && echo y || echo ies) from $IPJSON (backup $bak)"
        exit 0
    fi
    rm -f "$gone_file"
    echo "dedupe-plugin-installs: could not prune $IPJSON, which may have changed while it was read; nothing was written, re-run (backup $bak)" >&2
    exit 1
fi

command -v "$BIN" >/dev/null 2>&1 || [ -x "$BIN" ] || { echo "dedupe-plugin-installs: claude not found ('$BIN')" >&2; exit 2; }

list_json="$("$BIN" plugin list --json)" || { echo "dedupe-plugin-installs: 'claude plugin list --json' failed" >&2; exit 1; }
rows="$(printf '%s' "$list_json" | jq -r --arg id "$PLUGIN" '
    if type != "array" then error("not an array") else . end
    | .[] | select(.id == $id and (.scope == "local" or .scope == "project"))
    | [.scope, (.projectPath // "")] | @tsv')" || { echo "dedupe-plugin-installs: plugin list was not a JSON array" >&2; exit 1; }
total="$(printf '%s' "$list_json" | jq --arg id "$PLUGIN" '[.[] | select(.id == $id)] | length')"

n=0
removed=0
failed=0
stale=0
pruned=0
gone_tsv=""
while IFS=$'\t' read -r scope ppath; do
    [ -n "$scope" ] || continue
    ppath="${ppath//\\\\/\\}"
    n=$((n + 1))
    if [ "$APPLY" -eq 0 ]; then
        if [ -n "$ppath" ] && path_gone "$ppath"; then
            if [ -f "$IPJSON" ]; then
                printf 'would remove (gone path)  %-7s %s\n' "$scope" "$ppath"
            else
                printf 'would skip (stale)  %-7s %s\n' "$scope" "$ppath"; stale=$((stale + 1))
            fi
        elif [ -n "$ppath" ] && [ ! -d "$ppath" ]; then
            printf 'would skip (unreachable)  %-7s %s\n' "$scope" "$ppath"
        elif [ -n "$ppath" ] && reason="$(edit_reason "$ppath")"; then
            if [ -f "$IPJSON" ]; then
                printf 'would remove (%s)  %-7s %s\n' "$reason" "$scope" "$ppath"
            else
                printf 'would skip (stale)  %-7s %s\n' "$scope" "$ppath"; stale=$((stale + 1))
            fi
        else
            printf 'would remove  %-7s %s\n' "$scope" "${ppath:-(no projectPath)}"
        fi
        continue
    fi
    if [ -z "$ppath" ]; then
        printf 'SKIP  %-7s no projectPath on the entry\n' "$scope"; failed=$((failed + 1)); continue
    fi
    if path_gone "$ppath" || edit_reason "$ppath" >/dev/null; then
        if [ -f "$IPJSON" ]; then
            gone_tsv="${gone_tsv}${scope}"$'\t'"${ppath}"$'\n'
        else
            printf 'STALE  %-7s %s  (its entry can only be removed from %s, which is absent: nothing to prune)\n' "$scope" "$ppath" "$IPJSON"
            stale=$((stale + 1))
        fi
        continue
    fi
    if ( cd "$ppath" && "$BIN" plugin uninstall "$PLUGIN" --scope "$scope" --keep-data ) >/dev/null 2>&1; then
        printf 'removed  %-7s %s\n' "$scope" "$ppath"; removed=$((removed + 1))
    else
        printf 'FAIL  %-7s %s\n' "$scope" "$ppath"; failed=$((failed + 1))
    fi
done <<< "$rows"

if [ "$APPLY" -eq 1 ] && [ -n "$gone_tsv" ]; then
    gone_json="$(printf '%s' "$gone_tsv" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {scope: .[0], path: .[1]})')"
    bak="$IPJSON.bak-$(date +%Y%m%d-%H%M%S)-$$"
    if cp -p "$IPJSON" "$bak" \
       && new_json="$(jq --arg id "$PLUGIN" --argjson gone "$gone_json" '
            if (.plugins | type) != "object" then error("no plugins object") else . end
            | .plugins[$id] |= ((. // []) | map(select(
                . as $e | any($gone[]; .scope == $e.scope and .path == ($e.projectPath // "")) | not
              )))' "$IPJSON")" \
       && [ -n "$new_json" ] && printf '%s\n' "$new_json" | atomic_write "$IPJSON"; then
        while IFS=$'\t' read -r scope ppath; do
            [ -n "$scope" ] || continue
            printf 'pruned  %-7s %s\n' "$scope" "$ppath"; pruned=$((pruned + 1))
        done <<< "$gone_tsv"
    else
        while IFS=$'\t' read -r scope ppath; do
            [ -n "$scope" ] || continue
            printf 'FAIL  %-7s %s  (could not prune it from %s)\n' "$scope" "$ppath" "$IPJSON"; failed=$((failed + 1))
        done <<< "$gone_tsv"
    fi
fi

if [ "$APPLY" -eq 0 ]; then
    echo "dry-run: $n local/project install(s) of $PLUGIN of $total total; re-run with --apply to remove them (the user-scope entry stays)"
    [ "$stale" -eq 0 ] || echo "  $stale of them have a projectPath that no longer exists: --apply skips those and reports them STALE"
else
    echo "applied: removed $removed, failed $failed, stale $stale of $n local/project install(s) of $PLUGIN"
    [ "$pruned" -eq 0 ] || echo "  pruned $pruned gone-path entr$([ "$pruned" -eq 1 ] && echo y || echo ies) from $IPJSON (backup $bak)"
    [ "$failed" -eq 0 ] || exit 1
fi
