#!/usr/bin/env bash
# Resolver for the project's handover directory.
#
# Source this file and call `handover_root` (PURE, no fs mutation) or
# `handover_root_ensure` (creates the Mode A inline dir on demand).
#
# Resolution order:
#   1. $HANDOVER_DIR — explicit override. Must resolve to an existing
#      directory; otherwise the resolver fails-closed (rc=2) rather than
#      silently falling back, so a typo or unmounted external repo gets
#      caught immediately instead of writing to the wrong location.
#   2. <repo-root>/handovers — inline default. Used when HANDOVER_DIR is
#      unset.
#
# Mode names (used by /handover-link diagnostics):
#   A — inline:   HANDOVER_DIR unset, content under <repo>/handovers
#   B — external: HANDOVER_DIR set, content under that path
#
# Return codes:
#   0 — printed an absolute path to stdout
#   2 — HANDOVER_DIR was set but did not resolve to a directory, OR
#       Mode A inline path does not yet exist (pure `handover_root` only —
#       use `handover_root_ensure` if you need the dir created)
#
# Pure / side-effecting split (back-port from luna-brain):
#   - `handover_root` is now PURE — never mkdirs. Status/doctor/read-only
#     callers cannot trigger filesystem mutation as a side effect of a
#     read. Returns rc=2 with diagnostic when the Mode A inline dir is
#     missing.
#   - `handover_root_ensure` mkdirs the Mode A inline dir if missing, then
#     delegates to `handover_root`. Direct callers in himmel:
#     `scripts/handover/auto-commit.sh`,
#     `scripts/afk/morning-report.sh` and
#     `scripts/handover/generate-morning-briefing.sh` — write-op sites that
#     legitimately need the dir to exist. (setup.sh + flush.sh do NOT call
#     _ensure directly: setup.sh shells out to handover-link.sh doctor
#     which uses pure; flush.sh refuses Mode A explicitly and only runs
#     in Mode B where pure and _ensure behave identically.)
#
# Deployment guidance:
#   Mode A (inline <repo>/handovers/) is the default and works out of the
#   box. To centralize handover state in a separate repo (Mode B) — so
#   handover commits don't land on your feature branches — run
#   `/handover-setup`: it prompts for the location and writes HANDOVER_DIR
#   into <repo>/.env. The shell loader scripts/lib/load-dotenv.sh feeds
#   that value to handover scripts; you can also export it directly:
#
#       export HANDOVER_DIR="/abs/path/to/your-state-repo/handovers"
#
#   The bucket-layout layer (shipped 2026-05-25) splits
#   <state-root>/ into per-repo subfolders
#   (`cross/`, `himmel/`, `luna/`, `luna_brain/`). The v2 handover skill
#   auto-detects the layer when any bucket dir exists. This resolver
#   stays single-root; the bucket layer is applied by callers (skill +
#   handover/*.sh) on top of the resolved root.
#
# Sub-folders of a bucket: scripts/lib/handover-layout.tsv (`kind<TAB>folder`)
# names each once. Every writer and reader asks these PURE helpers (or the CLI
# form) and none names a folder literally; a caller that writes runs `mkdir -p`
# on the result.
#   handover_subdir <bucket> <kind>      -> <bucket>/<folder>; rc 2 on an unknown
#                                           kind or an unreadable table
#   handover_launcher <bucket> <label>   -> the launch/ file if present, else the
#                                           legacy top-level file if present, else
#                                           the launch/ path
#   handover_cloud_brief <bucket> <key>  -> the cloud-briefs/ file if present, else
#                                           the legacy top-level file, else the
#                                           cloud-briefs/ path
# CLI form, run only when the file is executed rather than sourced:
#   bash handover-path.sh subdir <bucket> <kind>
#   bash handover-path.sh launcher <bucket> <label>
#   bash handover-path.sh cloud-brief <bucket> <key>
# Seam: HANDOVER_LAYOUT_TABLE names another table file (tests).

# PURE resolver. No filesystem mutation. Returns rc=2 if Mode A inline
# dir doesn't yet exist — callers that legitimately need the dir
# created (bootstrap, write ops) should use `handover_root_ensure`.
handover_root() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        if [ -d "$HANDOVER_DIR" ]; then
            ( cd "$HANDOVER_DIR" && pwd )
            return 0
        fi
        echo "handover-path: HANDOVER_DIR='$HANDOVER_DIR' is not a directory" >&2
        return 2
    fi

    local repo_root
    if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
        echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
        return 2
    fi

    local inline="$repo_root/handovers"
    if [ ! -d "$inline" ]; then
        echo "handover-path: inline default '$inline' does not exist (call handover_root_ensure to create)" >&2
        return 2
    fi
    ( cd "$inline" && pwd )
}

# Side-effecting variant. mkdirs the Mode A inline dir if missing, then
# delegates to handover_root. No-op in Mode B (HANDOVER_DIR set).
handover_root_ensure() {
    if [ -z "${HANDOVER_DIR:-}" ]; then
        local repo_root
        if ! repo_root=$(git rev-parse --show-toplevel 2>/dev/null); then
            echo "handover-path: not inside a git repository and HANDOVER_DIR is unset" >&2
            return 2
        fi
        mkdir -p "$repo_root/handovers"
    fi
    handover_root
}

handover_mode() {
    if [ -n "${HANDOVER_DIR:-}" ]; then
        echo "B"
    else
        echo "A"
    fi
}

_hp_layout_table() {
    if [ -n "${HANDOVER_LAYOUT_TABLE:-}" ]; then
        printf '%s' "$HANDOVER_LAYOUT_TABLE"
        return 0
    fi
    case "${BASH_SOURCE[0]}" in
        */*) printf '%s/handover-layout.tsv' "${BASH_SOURCE[0]%/*}" ;;
        *) printf './handover-layout.tsv' ;;
    esac
}

handover_subdir() {
    local _hs_bucket="${1:-}" _hs_kind="${2:-}" _hs_table _hs_k _hs_f
    if [ -z "$_hs_bucket" ] || [ -z "$_hs_kind" ]; then
        echo "handover-path: usage: handover_subdir <bucket> <kind>" >&2
        return 2
    fi
    _hs_table="$(_hp_layout_table)"
    if [ ! -r "$_hs_table" ]; then
        echo "handover-path: layout table '$_hs_table' is not readable" >&2
        return 2
    fi
    while IFS=$'\t' read -r _hs_k _hs_f || [ -n "$_hs_k" ]; do
        case "$_hs_k" in ''|'#'*) continue ;; esac
        if [ "$_hs_k" = "$_hs_kind" ] && [ -n "$_hs_f" ]; then
            case "/$_hs_f/" in
                /./*|*/../*|//*)
                    echo "handover-path: layout folder '$_hs_f' must be a relative name inside the bucket" >&2
                    return 2 ;;
            esac
            printf '%s/%s\n' "${_hs_bucket%/}" "$_hs_f"
            return 0
        fi
    done < "$_hs_table"
    echo "handover-path: unknown sub-folder kind '$_hs_kind'" >&2
    return 2
}

handover_launcher() {
    local _hl_bucket="${1:-}" _hl_label="${2:-}" _hl_dir
    if [ -z "$_hl_label" ]; then
        echo "handover-path: usage: handover_launcher <bucket> <label>" >&2
        return 2
    fi
    _hl_dir="$(handover_subdir "$_hl_bucket" launch)" || return 2
    if [ -f "$_hl_dir/launch-$_hl_label.sh" ]; then
        printf '%s\n' "$_hl_dir/launch-$_hl_label.sh"
    elif [ -f "${_hl_bucket%/}/launch-$_hl_label.sh" ]; then
        printf '%s\n' "${_hl_bucket%/}/launch-$_hl_label.sh"
    else
        printf '%s\n' "$_hl_dir/launch-$_hl_label.sh"
    fi
}

handover_cloud_brief() {
    local _hc_bucket="${1:-}" _hc_key="${2:-}" _hc_dir
    if [ -z "$_hc_key" ]; then
        echo "handover-path: usage: handover_cloud_brief <bucket> <key>" >&2
        return 2
    fi
    _hc_dir="$(handover_subdir "$_hc_bucket" cloud-brief)" || return 2
    if [ -f "$_hc_dir/cloud-brief-$_hc_key.md" ]; then
        printf '%s\n' "$_hc_dir/cloud-brief-$_hc_key.md"
    elif [ -f "${_hc_bucket%/}/cloud-brief-$_hc_key.md" ]; then
        printf '%s\n' "${_hc_bucket%/}/cloud-brief-$_hc_key.md"
    else
        printf '%s\n' "$_hc_dir/cloud-brief-$_hc_key.md"
    fi
}

# _arm_realpath_walk <path> -- pure-bash `realpath -m`: resolve every existing
# directory component physically (cd -P) and normalise ./.. lexically past the
# first missing one. For hosts whose realpath lacks -m (macOS/BSD) and that have
_arm_realpath_walk() {
    local _in="$1" _cur="" _seg _rest _phys
    [ -n "$_in" ] || return 1
    case "$_in" in /*) ;; *) _in="$PWD/$_in" ;; esac
    _rest="${_in#/}"
    while [ -n "$_rest" ]; do
        case "$_rest" in
            */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
            *) _seg="$_rest"; _rest="" ;;
        esac
        case "$_seg" in
            ""|.) continue ;;
            ..) _cur="${_cur%/*}"; continue ;;
        esac
        if [ -d "$_cur/$_seg" ] && _phys=$(cd -P "$_cur/$_seg" 2>/dev/null && pwd -P); then
            _cur="${_phys%/}"
        else
            _cur="$_cur/$_seg"
        fi
    done
    printf '%s\n' "${_cur:-/}"
}

# Canonicalise a path, tolerating non-existent ones: GNU realpath -m, else
# armored python3 pathlib, else a pure-bash walk (_arm_realpath_walk), else the
# input unchanged (best effort). Shared by arm-resume.sh's scheduler identity
# and the arms-registry contract so those two keys cannot drift
_arm_realpath() {
    local _p=""
    # prim-ok: on the hook hot path, where sourcing prim.sh adds a process to every hook; canon_path also needs an existing path and this one tolerates a missing one (realpath -m)
    _p=$(realpath -m "$1" 2>/dev/null) || _p=""
    if [ -z "$_p" ] && command -v py_armor_capture >/dev/null 2>&1; then
        if py_armor_capture -c 'import sys,pathlib;print(pathlib.Path(sys.argv[1]).resolve(strict=False))' "$1" 2>/dev/null; then
            _p="$PY_ARMOR_OUT"
        fi
    fi
    [ -n "$_p" ] || _p=$(_arm_realpath_walk "$1") || _p=""
    [ -n "$_p" ] || _p="$1"
    printf '%s\n' "$_p"
}

# _hp_ascii_lower <value> -- fold ASCII into $_HP_LOWER without a subprocess.
# bash 3.2 has no ${value,,}; arms-registry rewrites cannot afford a `tr` fork
# for every row that reaches the migration matcher.
_HP_LOWER=""
_hp_ascii_lower() {
    local _hp_s="$1" _hp_i=0 _hp_ch _hp_prefix
    local _hp_upper=ABCDEFGHIJKLMNOPQRSTUVWXYZ _hp_lower=abcdefghijklmnopqrstuvwxyz
    _HP_LOWER=""
    while [ "$_hp_i" -lt "${#_hp_s}" ]; do
        _hp_ch="${_hp_s:$_hp_i:1}"
        case "$_hp_ch" in
            # Explicit list, NOT [A-Z]: a range expands by locale collation and
            # under en_US on bash 3.2 also matches lowercase.
            [ABCDEFGHIJKLMNOPQRSTUVWXYZ])
                _hp_prefix="${_hp_upper%%"$_hp_ch"*}"
                _hp_ch="${_hp_lower:${#_hp_prefix}:1}"
                ;;
        esac
        _HP_LOWER="$_HP_LOWER$_hp_ch"
        _hp_i=$((_hp_i + 1))
    done
}

# _arm_cache_dir_ensure (below) gives a top-level process ONE PRIVATE scratch
# dir backing the identity memo. Sourcing this library only defines functions:
# it makes no directory and runs no search, so a hook that never memoizes costs
# nothing. Every call site of _arm_identity_path is `x=$(_arm_identity_path
# ...)`; command substitution forks a SUBSHELL, so an in-memory cache variable
# set inside it dies with it. A FILE survives the subshell boundary.
#
# Created via `mktemp -d`: a path derived from `$$` alone in the SHARED,
# world-writable temp dir is predictable, so another local user could pre-plant
# a symlink at that exact path and have this script's `>`/`>>` write through it
# onto any file the invoking user can write. `mktemp -d` is atomic (O_EXCL) and
# mode 0700, so no other user can occupy or peek into it first, and its name is
# not derived from the PID, so a recycled PID never inherits a stale cache.
#
# Minted ONCE per process and exported: subshells and children forked AFTER the
# mint inherit the exported value (bash propagates the environment INTO a fork,
# just not back OUT of one), so every subshell shares the SAME directory.
#
# No EXIT trap on purpose: a bare `trap ... EXIT` from a sourced library
# SILENTLY OVERWRITES the caller's own EXIT trap (arm-resume.sh owns one) instead
# of chaining, and this file is sourced by more than one caller. A hook killed
# by its timeout gets SIGKILL and runs no trap either. Self-cleaning instead:
# _arm_cache_dir_ensure sweeps this library's own >1-day-old cache dirs before
# it creates a new one, at most once an hour per user and swept directory.
#
# OWNERSHIP is the primary guard: no
# content-shape heuristic, however narrow, can be airtight against a
# DELIBERATE adversary who knows the heuristic and crafts a directory to
# pass it — the round-3/round-4 fixes (name + regular-file checks) each
# closed one such bypass, but the reviewer's round-5 point is structural,
# not another bypass to patch: only an OWNERSHIP check can prove this
# process is the one that created a candidate, full stop. `[ -O "$_stale" ]`
# is a bash BUILTIN test (no `stat`/`id` subprocess) that is true iff the
# path's owner is this process's effective UID — a foreign-owned directory
# can never pass it regardless of what an adversary puts inside it, closing
# the "privileged process deletes another user's data" class this whole
# thread has been circling. The content-shape check (name + `-f`, CR rounds
# 3-4) stays as defense-in-depth: ownership alone would still permit
# deleting a SELF-owned directory that happens to share the glob but isn't
# actually one of ours (e.g. one the operator created by hand for something
# else) — the shape check catches that case, ownership catches the
# adversarial one; together they cover both.
#
# AGE IS THE FIRST FILTER, and it costs ONE `find` for the whole
# sweep. It used to be the LAST: the loop paid a `basename` fork per entry
# inside every candidate dir plus a `find` fork per dir, and only then asked
# whether the dir was even old enough to delete. Since this GC runs at SOURCE
# time on every arm-resume / queue-lock / cap-reset-time / resume-slot
# invocation, and each of those invocations leaks one more cache dir, the
# sweep got monotonically slower as the leak grew -- ~3 forks x every dir that
# had ever leaked. Measured on OVERLORD8: 1034 dirs present, of which exactly 2
# were age-eligible, and the sweep burned 23s of a 28s dry-run arm (forks
# add up). Hoisting the age test makes the expensive per-entry work run
# only on the handful of dirs that can actually be deleted.
#
# The aggregate find is newline-delimited and read back with `while read`, so
# a directory name containing a literal newline would split into two lines --
# the 2nd line would reach the loop body without having been through the
# `-mmin +1440` test itself, AND it would be a bare relative fragment (e.g.
# find prints "$TMPDIR/arm-resume-cache.x\nfoo" -> line 2 is "foo", resolved
# against cwd, not $TMPDIR) that could point outside $TMPDIR entirely.
# Guarded two ways right before the rm: a containment check (the candidate's
# path must still literally start with "$TMPDIR/arm-resume-cache." -- no
# split second line can ever carry that prefix, which structurally kills the
# whole class) and a per-candidate age re-check (find -maxdepth 0). Only the
# handful of dirs that survive the pre-filter + ownership + shape checks pay
# those forks, so the single-find performance win above is untouched
# (measured: 2 of 1034).
#
# BOTH guards below are UNCHANGED and still gate every `rm`: ownership (`-O`,
# the primary anti-adversary check argued above) and the content-shape check.
# The shape check now uses `${_entry##*/}` -- bash parameter expansion with
# semantics identical to `basename` here, minus the fork.
_arm_cache_dir_gc() {
    local _stale _entry _looks_ours _aged
    # `-name` BEFORE `-type`/`-mmin` on purpose: find evaluates left to right,
    # so the cheap name match runs first and only the ~matching entries get
    # stat'd -- $TMPDIR can hold tens of thousands of unrelated files.
    _aged=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'arm-resume-cache.*' -type d -mmin +1440 2>/dev/null) || _aged=""
    [ -n "$_aged" ] || return 0
    while IFS= read -r _stale; do
        [ -n "$_stale" ] || continue
        [ -d "$_stale" ] || continue
        [ -O "$_stale" ] || continue
        _looks_ours=1
        for _entry in "$_stale"/* "$_stale"/.[!.]* "$_stale"/..?*; do
            [ -e "$_entry" ] || continue
            if [ -f "$_entry" ]; then
                case "${_entry##*/}" in
                    identity|cygpath-avail) ;;   # cygpath-avail: legacy cache file, still reaped
                    *) _looks_ours=0 ;;
                esac
            else
                _looks_ours=0
            fi
        done
        [ "$_looks_ours" -eq 1 ] || continue
        # Containment: a newline-split 2nd line from the aggregate find is a
        # bare fragment, not a path rooted at $TMPDIR -- reject anything that
        # doesn't literally start with our own prefix (see comment above the
        # loop). No split line can ever carry it, so this alone kills the
        # whole class; checked first since it's the cheapest of the two.
        case "$_stale" in
            "${TMPDIR:-/tmp}"/arm-resume-cache.*) ;;
            *) continue ;;
        esac
        # Re-verify age for THIS candidate: the aggregate find above is a
        # newline-delimited pre-filter, and a dir name with an embedded
        # newline could otherwise slip an unaged line past it (see comment
        # above the loop). Only reached by candidates that already passed
        # ownership + shape, so this is ~1 extra fork per actually-stale dir.
        [ -n "$(find "$_stale" -maxdepth 0 -mmin +1440 2>/dev/null)" ] || continue
        rm -rf "$_stale" 2>/dev/null || true
    done <<< "$_aged"
}
# _arm_cache_dir_usable -- rc 0 iff $_ARM_CACHE_DIR is set AND still exists
# AND is writable AND is owned by this user. The variable being non-empty proves
# nothing: it is EXPORTED, so every descendant process and any long-lived shell
# keeps it for as long as it lives, while the directory can vanish under it (a
# reboot that wipes /tmp, or the GC above deleting a directory older than 1440
# minutes). The consumers therefore re-check usability at each call rather than
# trusting the variable. The ownership test (a builtin, no fork) means a
# directory another user re-created at an inherited path is never read or
# written: the lookup computes uncached.
_arm_cache_dir_usable() {
    [ -n "${_ARM_CACHE_DIR:-}" ] && [ -d "$_ARM_CACHE_DIR" ] && [ -w "$_ARM_CACHE_DIR" ] && [ -O "$_ARM_CACHE_DIR" ]
}

# _arm_cache_dir_gc_rate_limited -- run _arm_cache_dir_gc at most once an hour
# per user and swept directory. The stamp lives under the user's own home, not
# in world-writable /tmp: $HOME/.himmel/state/arm-resume-cache-gc.stamp, a
# regular file holding the ${TMPDIR:-/tmp} of the last sweep; its mtime is the
# time of that sweep. The stamp is usable iff HOME is set, the state dir already
# exists (this function never creates it, so a home that has no state dir is not
# written to), and the stamp is missing or a regular, user-owned, non-symlink
# file; an unusable stamp gives an unthrottled sweep and is never written
# through. A sweep is skipped only when the stamp records THIS directory and is
# between 0 and 60 minutes old, so a sweep of one TMPDIR never suppresses the
# sweep of another and a future-dated stamp (a clock that jumped back) is stale.
# The stamp is claimed before the sweep, so a concurrent process skips. Returns
# 0 on every path: it runs under the caller's `set -euo pipefail`, so `HOME` is
# read as ${HOME:-} (an unset variable is fatal under -u even inside an `||`).
_arm_cache_dir_gc_rate_limited() {
    local _st _stamp _tmp _last=""
    _tmp="${TMPDIR:-/tmp}"
    [ -n "${HOME:-}" ] || { _arm_cache_dir_gc || true; return 0; }
    _st="${HOME:-}/.himmel/state"
    _stamp="$_st/arm-resume-cache-gc.stamp"
    [ -d "$_st" ] || { _arm_cache_dir_gc || true; return 0; }
    if [ -L "$_stamp" ] || { [ -e "$_stamp" ] && { [ ! -f "$_stamp" ] || [ ! -O "$_stamp" ]; }; }; then
        _arm_cache_dir_gc || true
        return 0
    fi
    if [ -e "$_stamp" ]; then
        IFS= read -r _last 2>/dev/null <"$_stamp" || true
        if [ "$_last" = "$_tmp" ] &&
            [ -n "$(find "$_stamp" -maxdepth 0 -mmin -60 ! -mmin -0 2>/dev/null || true)" ]; then
            return 0
        fi
    fi
    printf '%s\n' "$_tmp" 2>/dev/null >"$_stamp" || true
    _arm_cache_dir_gc || true
    return 0
}

# _arm_cache_dir_ensure -- give this process (and the subshells and children it
# starts afterwards) one private memo dir. Call it in the top-level shell BEFORE
# any $(...) lookup; inside a subshell it does nothing, since a mint there would
# die with the subshell and leak one dir per call. rc 0 always, so it is safe
# under `set -euo pipefail`. An inherited usable directory is kept.
_arm_cache_dir_ensure() {
    _arm_cache_dir_usable && return 0
    [ "${BASH_SUBSHELL:-0}" -eq 0 ] || return 0
    _arm_cache_dir_gc_rate_limited || true
    # prim-ok: on the hook hot path, where sourcing prim.sh would add a process to every hook; the arm-resume-cache. prefix is reaped by _arm_cache_dir_gc
    _ARM_CACHE_DIR=$(mktemp -d -t arm-resume-cache.XXXXXX 2>/dev/null) || _ARM_CACHE_DIR=""
    export _ARM_CACHE_DIR
    return 0
}

# _arm_identity_path <path> -- the canonical handover identity first shipped
# in arm-resume.sh for scheduler-row dedup. It lives in this
# shared library now because queue-lock.sh must consume the exact same identity
# from arms.jsonl. On macOS the path is case-folded when the volume is
# case-insensitive; Linux paths retain case because it can distinguish real
# files there.
#
# Memoized per (raw input, raw $PLATFORM override) pair in $_ARM_CACHE_DIR
# (falls back to always recomputing when the dir could not be created): a
# single arm calls this on the SAME path (e.g. the handover root, from both
# the scheduler-identity call site and the registry-dedup call site) more
# than once, and each call was re-spawning `realpath` for an
# identical answer — measured at ~30% of a dry-run's wall time,
# and 32% of its total subprocess/statement volume. $PLATFORM is the only
# OTHER input this function's output depends on (test-handover-path.sh calls
# it as `PLATFORM=macos _arm_identity_path ...` to exercise the macOS
# branch on a Linux dev box) — omitting it from the key served a stale
# cross-platform answer back the moment two calls shared a path but not a
# $PLATFORM (caught by T8d in review).
#
# One `path<US>platform<US>ostype<US>cwd<US>value` line per memoized tuple,
# `<US>` = ASCII Unit Separator (0x1F, never a whitespace-class IFS char). A
# first draft used a literal tab: bash's `read` treats any WHITESPACE-class
# IFS character (space/tab/newline, always whitespace-role regardless of what
# IFS is set to) as COLLAPSING — adjacent tabs merge into one delimiter, so
# the common case (`$PLATFORM` unset -> an EMPTY middle field,
# `path<TAB><TAB>value`) split as path/value/"" instead of path/""/value,
# silently missing on every lookup. 0x1F is
# not whitespace-class, so `read` splits on it exactly, empty fields
# included — a plain `read -r` split stays a safe, dependency-free lookup
# with no `grep`/`awk` subprocess spent just to consult the cache. $PWD is in
# the key too: _arm_realpath resolves a
# RELATIVE `$1` against the CURRENT directory, so the same relative-path
# STRING can legitimately mean two different files across a `cd` — keying on
# text alone would serve the wrong directory's answer back. $OSTYPE is in the
# key too: it is the OTHER input the
# auto-detect branch below reads when $PLATFORM is unset, so a caller
# overriding $OSTYPE instead of $PLATFORM (the same override shape
# test-handover-path.sh already exercises for $PLATFORM) hit the identical
# stale-cross-platform-answer class T8c/T8d caught for $PLATFORM. Residual
# a path,
# $PLATFORM, $OSTYPE, or $PWD containing a literal 0x1F or newline byte would
# still break the split — POSIX allows any byte but NUL/`/` in a path, so
# this is not a hard guarantee, only true for every realistic value on this
# codebase's actual call sites. Escaping it fully is out of proportion for a
# same-process memoization cache; revisit if that ever becomes real.
_arm_identity_path() {
    local _p _platform="${PLATFORM:-}" _os _key_path _key_plat _key_os _key_cwd _val _cf=""
    _arm_cache_dir_usable && _cf="$_ARM_CACHE_DIR/identity"
    if [ -n "$_cf" ] && [ -r "$_cf" ]; then
        while IFS=$'\037' read -r _key_path _key_plat _key_os _key_cwd _val; do
            if [ "$_key_path" = "$1" ] && [ "$_key_plat" = "$_platform" ] \
               && [ "$_key_os" = "${OSTYPE:-}" ] && [ "$_key_cwd" = "$PWD" ]; then
                printf '%s' "$_val"
                return 0
            fi
        done < "$_cf"
    fi
    _p=$(_arm_realpath "$1")
    if [ -z "$_platform" ]; then
        _os="${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}"
        case "$_os" in
            linux*|Linux*)   _platform=linux ;;
            darwin*|Darwin*) _platform=macos ;;
        esac
    fi
    if [ "$_platform" = macos ]; then
        # APFS is case-insensitive by default, so Foo.md and foo.md
        # are one file. Fold only when the lowercased path exists AND is the
        # same file (-ef); a case-sensitive volume, a missing path or a distinct
        # file keeps today's identity (fail safe).
        _hp_ascii_lower "$_p"
        if [ "$_HP_LOWER" != "$_p" ] && [ -e "$_HP_LOWER" ] && [ "$_HP_LOWER" -ef "$_p" ]; then
            _p="$_HP_LOWER"
        fi
    fi
    # stderr redirected FIRST (redirections apply left to right, so a failed
    # `>>` open reports onto the ALREADY-redirected fd2) so it never reaches
    # the real stderr even if $_ARM_CACHE_DIR vanished between the usability
    # check and here.
    [ -n "$_cf" ] && { printf '%s\037%s\037%s\037%s\037%s\n' "$1" "${PLATFORM:-}" "${OSTYPE:-}" "$PWD" "$_p" 2>/dev/null >> "$_cf" || true; }
    printf '%s' "$_p"
}

# _arm_registry_identity_root <handover-root> -- canonicalize the loop-invariant
# root once before an arms-registry scan/rewrite.
_arm_registry_identity_root() {
    _arm_identity_path "$1"
}

# _arm_registry_identity_from_canonical <canonical-handover> <canonical-root>
# -- format the durable cross-machine key without re-canonicalizing either path.
_arm_registry_identity_from_canonical() {
    local _ho="$1" _root="$2" _key
    case "$_ho" in
        "$_root"/*)
            # Root-relative keys ARE folded on every platform: this is the
            # cross-machine dedup key, and a peer on a case-insensitive volume
            # can legitimately spell the same in-root handover with different
            # case. Both sides must
            # fold or they disagree. State the cost of that collision at full
            # strength rather than at its mildest (CR round, [glm-2]): across
            # hosts it is a refusal, overridable with --force, but a SAME-HOST
            # re-arm goes through _arm_registry_replace_and_append, which
            # retires the colliding record — so on a case-sensitive filesystem
            # two in-root handovers differing only by case would silently cost
            # one of them its pending row, not merely earn a refusal. That is
            # accepted because the line above is a real precondition, not a
            # hope: case-distinct sibling handovers do not legitimately coexist
            # inside one handover root. Folding is still right for the branch
            # that must survive a case-insensitive peer spelling the same file
            # differently; NOT folding here would trade this bounded,
            # out-of-contract collision for the unbounded in-contract failure
            # the ticket exists to prevent (two machines disagreeing on the key
            # and both firing). The absolute branch below folds nothing,
            # precisely because it makes no cross-machine promise to keep.
            _key="root-relative:${_ho#"$_root"/}"
            _hp_ascii_lower "$_key"
            printf '%s' "$_HP_LOWER"
            ;;
        *)
            # Absolute (outside-root) keys keep their case. This branch already
            # carries the documented cross-layout limitation — it makes no
            # cross-machine promise — so folding buys nothing here, while on a
            # case-sensitive filesystem it would ERASE a distinction that really
            # exists: /work/Foo.md and /work/foo.md are two different files with
            # two different scheduler identities, and one folded key would let
            # a re-arm prune or a queue-lock consume retire the OTHER handover's
            # pending record.
            printf 'absolute:%s' "$_ho"
            ;;
    esac
}

# _arm_registry_identity_path_from_root <handover-path> <canonical-root> --
# canonicalize only the row path; callers hoist the root out of hot loops.
_arm_registry_identity_path_from_root() {
    local _ho
    _ho=$(_arm_identity_path "$1")
    _arm_registry_identity_from_canonical "$_ho" "$2"
}

# _arm_registry_identity_path <handover-path> <handover-root> -- durable
# cross-machine arms-registry key. Paths under the handover root
# are stored ROOT-RELATIVE; outside-root paths retain a canonical absolute key.
_arm_registry_identity_path() {
    local _root
    _root=$(_arm_registry_identity_root "$2")
    _arm_registry_identity_path_from_root "$1" "$_root"
}

# --- flat-JSON helpers for the handover lock/registry files ---
# Shared by scripts/handover/queue-lock.sh and scripts/handover/arm-resume.sh
# (both already source this lib) for owner.json and the cross-machine arms
# registry (.locks/arms.jsonl). PURE BASH, ZERO FORKS by design: results are
# returned in globals (_HP_ESC / _HP_FIELD), not on stdout, so hot rewrite
# loops can call them per line without a command substitution -- the CR
# round-3 Critical measured the previous printf|grep|head|sed pipelines at
# ~185-200ms/LINE on a slow-fork host (8+ forks each), which let a ~300-line
# registry rewrite outlive the arms-mutex's own 60s staleness expiry.

# _hp_json_escape <value> -- JSON-escape a string value into $_HP_ESC
# (backslashes doubled, double quotes escaped). The inverse pairing of
# _hp_json_field below: what one writes, the other reads back verbatim.
_HP_ESC=""
_hp_json_escape() {
    _HP_ESC="${1//\\/\\\\}"
    _HP_ESC="${_HP_ESC//\"/\\\"}"
}

# _hp_json_field <json-string> <key> -- extract the string value of a flat
# "key":"value" field into $_HP_FIELD (empty on miss/malformed). The value
# is returned in its RAW (still-escaped) form, so comparisons stay
# escaped-vs-escaped against _hp_json_escape output. Escape-AWARE: the
# value ends at the first UNESCAPED closing quote -- an escaped quote is
# recognized by trailing-backslash parity (odd run of backslashes before
# the quote = the quote is escaped and part of the value), so values
# containing \" and backslash runs extract correctly on every platform
# (macOS/Linux paths may legally contain double quotes). First occurrence
# of the key wins, matching the grep|head -1 extractors this replaces.
_HP_FIELD=""
_hp_json_field() {
    local _hp_rest _hp_chunk _hp_bs
    _HP_FIELD=""
    case "$1" in
        *"\"$2\":\""*) ;;
        *) return 0 ;;
    esac
    _hp_rest="${1#*"\"$2\":\""}"
    while :; do
        _hp_chunk="${_hp_rest%%\"*}"
        if [ "$_hp_chunk" = "$_hp_rest" ]; then
            # no closing quote at all -- malformed field, report a miss
            _HP_FIELD=""
            return 0
        fi
        _HP_FIELD="$_HP_FIELD$_hp_chunk"
        _hp_rest="${_hp_rest#*\"}"
        # trailing-backslash run of the chunk; ## leaves the chunk intact
        # when it is ALL backslashes (no non-backslash to anchor on).
        _hp_bs="${_hp_chunk##*[!\\]}"
        if [ $(( ${#_hp_bs} % 2 )) -eq 0 ]; then
            return 0   # even parity: the quote was unescaped -- value ends
        fi
        _HP_FIELD="$_HP_FIELD\""   # odd parity: escaped quote, keep scanning
    done
}

# _hp_json_unescape <escaped-value> -- decode JSON into $_HP_UNESC. A
# malformed escape or unsupported Unicode clears the result and sets
# $_HP_UNESC_OK=0 (not a failing return, for callers under errexit).
# ASCII Unicode uses octal printf for Bash 3.2; NUL cannot exist in Bash.
_HP_UNESC=""
_HP_UNESC_OK=1
_hp_json_unescape() {
    local _hp_s="$1" _hp_i=0 _hp_ch _hp_hex _hp_num _hp_oct
    _HP_UNESC=""
    _HP_UNESC_OK=1
    while [ "$_hp_i" -lt "${#_hp_s}" ]; do
        _hp_ch="${_hp_s:$_hp_i:1}"
        if [ "$_hp_ch" = "\\" ]; then
            _hp_i=$((_hp_i + 1))
            _hp_ch="${_hp_s:$_hp_i:1}"
            case "$_hp_ch" in
                '/'|'"'|"\\") ;;
                b) _hp_ch=$'\b' ;;
                f) _hp_ch=$'\f' ;;
                n) _hp_ch=$'\n' ;;
                r) _hp_ch=$'\r' ;;
                t) _hp_ch=$'\t' ;;
                u)
                    _hp_hex="${_hp_s:$((_hp_i + 1)):4}"
                    case "$_hp_hex" in
                        [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
                            _hp_num=$((16#$_hp_hex))
                            if [ "$_hp_num" -gt 0 ] && [ "$_hp_num" -le 127 ]; then
                                printf -v _hp_oct '%03o' "$_hp_num"
                                printf -v _hp_ch '%b' "\\$_hp_oct"
                                _hp_i=$((_hp_i + 4))
                            else
                                _HP_UNESC_OK=0
                            fi ;;
                        *) _HP_UNESC_OK=0 ;;
                    esac ;;
                *) _HP_UNESC_OK=0 ;;
            esac
        fi
        if [ "$_HP_UNESC_OK" -eq 0 ]; then
            _HP_UNESC=""
            return 0
        fi
        _HP_UNESC="$_HP_UNESC$_hp_ch"
        _hp_i=$((_hp_i + 1))
    done
}

# _hp_path_quick_normalize <path> <fold-case> -- cheap
# legacy-row filter into $_HP_PATH_NORM. It deliberately does not resolve the
# filesystem; false positives only spend one rare canonicalization, while the
# basename/symlink gate below rejects ordinary unrelated rows without a fork.
_HP_PATH_NORM=""
_hp_path_quick_normalize() {
    _HP_PATH_NORM="$1"
    if [ "$2" -eq 1 ]; then
        _hp_ascii_lower "$_HP_PATH_NORM"; _HP_PATH_NORM="$_HP_LOWER"
    fi
}

# _hp_arms_record_matches_path <json-line> <raw-path> <registry-key>
# <canonical-root> -- set $_HP_ARMS_MATCH to 1 when an arms.jsonl record
# identifies this handover. New records match the canonical handover-key.
# Legacy raw-only records first take a fork-free normalized path/basename gate;
# only plausible aliases fall back to filesystem canonicalization. A
# nonmatching key also falls through for partial-deployment compatibility.
_HP_ARMS_MATCH=0
_hp_arms_record_matches_path() {
    local _hp_line="$1" _hp_raw="$2" _hp_key="$3" _hp_root="$4"
    local _hp_stored_key _hp_stored_raw _hp_key_esc _hp_raw_esc _hp_legacy_key
    local _hp_stored_norm _hp_raw_norm _hp_stored_leaf _hp_raw_leaf
    local _hp_fold=0
    _HP_ARMS_MATCH=0

    _hp_json_escape "$_hp_key"; _hp_key_esc="$_HP_ESC"
    _hp_json_field "$_hp_line" handover-key; _hp_stored_key="$_HP_FIELD"
    if [ -n "$_hp_stored_key" ] && [ "$_hp_stored_key" = "$_hp_key_esc" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_json_field "$_hp_line" handover; _hp_stored_raw="$_HP_FIELD"
    [ -n "$_hp_stored_raw" ] || return 0
    _hp_json_escape "$_hp_raw"; _hp_raw_esc="$_HP_ESC"
    if [ "$_hp_stored_raw" = "$_hp_raw_esc" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_json_unescape "$_hp_stored_raw"
    [ "$_HP_UNESC_OK" -eq 1 ] || return 0
    case "$_hp_key" in
        root-relative:*) _hp_fold=1 ;;
    esac
    _hp_path_quick_normalize "$_HP_UNESC" "$_hp_fold"
    _hp_stored_norm="$_HP_PATH_NORM"
    _hp_path_quick_normalize "$_hp_raw" "$_hp_fold"
    _hp_raw_norm="$_HP_PATH_NORM"
    if [ "$_hp_stored_norm" = "$_hp_raw_norm" ]; then
        _HP_ARMS_MATCH=1
        return 0
    fi

    _hp_stored_leaf="${_hp_stored_norm##*/}"
    _hp_raw_leaf="${_hp_raw_norm##*/}"
    # Probe BOTH sides for a symlink, not just the stored one. The gate exists to
    # reject unrelated rows without a fork, and differing leaf names are the cheap
    # signal for that -- but a symlink on EITHER side can legitimately make two
    # different leaf names denote one file. Testing only the stored path made the
    # gate asymmetric: a queried handover that is itself a symlink to a
    # differently-named target, whose target spelling is what the registry stored,
    # was rejected here even though the canonical keys below would have matched --
    # a missed duplicate-arm on the foreign scan and a stale same-host record that
    # survives the rewrite.
    if [ "$_hp_stored_leaf" != "$_hp_raw_leaf" ] \
        && [ ! -L "$_HP_UNESC" ] && [ ! -L "$_hp_raw" ]; then
        return 0
    fi
    _hp_legacy_key=$(_arm_registry_identity_path_from_root "$_HP_UNESC" "$_hp_root")
    [ "$_hp_legacy_key" = "$_hp_key" ] && _HP_ARMS_MATCH=1
    return 0
}

# _hp_session_stem_num <basename.md> -- parse a handover session filename
# into $_HP_STEM (series name) + $_HP_NUM (worker number string, may carry
# leading zeros e.g. "01"). Used by auto-commit.sh's write-time half of the
# one-file-per-worker guard (the arm-time half already landed
# independently in arm-resume.sh as the rc-17 split-worker check -- this helper is
# not shared with it).
#
# Matches "<stem>-<digits>.md" -- the greedy `.+` plus the right-anchored
# `-([0-9]+)\.md$` naturally picks the LAST hyphen-number run, so a stem that
# itself contains digits (e.g. "PROJ-654-dispatch-session-25.md") still
# splits correctly (stem="PROJ-654-dispatch-session", num="25"). The
# supported unnumbered worker-1 spelling "<stem>.md" maps to the same stem with
# num="1", so "<stem>.md" + "<stem>-2.md" cannot bypass the write-time guard.
#
# A bare-ticket-key stem is rejected (CR findings, codex-1 Important x2): a
# JIRA project key is, by this codebase's own convention, an all-caps token
# (HIMMEL, LUNA, GGS, ...). "PROJ-1830.md" parses as stem="PROJ"
# num="1830" -- indistinguishable from a real worker number -- so two unrelated
# tickets' one-off notes ("PROJ-1830.md" + "PROJ-1831.md") would collide
# on the same stem and false-refuse a commit with no actual worker split.
# Rejecting every hyphen-free stem was too broad a fix: it also silently
# stopped catching the guard's own documented examples ("foo-25.md" +
# "foo-26.md", "foo.md" + "foo-2.md") which use ordinary lowercase/mixed-case
# single-token stems. Only a stem that is ITSELF all-caps alnum (matches
# ^[A-Z][A-Z0-9]*$ -- looks like nothing but a project key) is rejected;
# any other single-token stem (lowercase or mixed-case) is still a valid
# worker-series name.
#
# Returns 1 (no match, both globals cleared) when the basename is not a
# Markdown handover filename, or its stem is a bare ticket-key-shaped token.
_HP_STEM=""
_HP_NUM=""
_hp_session_stem_num() {
    _HP_STEM=""
    _HP_NUM=""
    if [[ "$1" =~ ^(.+)-([0-9]+)\.md$ ]]; then
        _HP_STEM="${BASH_REMATCH[1]}"
        _HP_NUM="${BASH_REMATCH[2]}"
        if [[ "$_HP_STEM" =~ ^[A-Z][A-Z0-9]*$ ]]; then
            _HP_STEM=""; _HP_NUM=""; return 1
        fi
        return 0
    fi
    if [[ "$1" =~ ^(.+)\.md$ ]]; then
        _HP_STEM="${BASH_REMATCH[1]}"
        _HP_NUM="1"
        if [[ "$_HP_STEM" =~ ^[A-Z][A-Z0-9]*$ ]]; then
            _HP_STEM=""; _HP_NUM=""; return 1
        fi
        return 0
    fi
    return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        subdir) shift; handover_subdir "$@"; exit $? ;;
        launcher) shift; handover_launcher "$@"; exit $? ;;
        cloud-brief) shift; handover_cloud_brief "$@"; exit $? ;;
        *) echo "usage: handover-path.sh subdir <bucket> <kind> | launcher <bucket> <label> | cloud-brief <bucket> <key>" >&2; exit 2 ;;
    esac
fi
