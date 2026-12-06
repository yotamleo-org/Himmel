#!/usr/bin/env bash
# worker-pretrust.sh <lane> <dir>
#
# Pre-accept Claude Code's folder-trust state for a worker's working directory so a
# headed worker does not park at the "Is this a project you trust?" prompt (the
# operator is not there to click it). Claude Code gates project hooks on the
# same flag (hooksSkippedByTrust / hookModulesAwaitTrust read the trust state,
# there is no separate hooks-approval key in the CLI), so the one
# projects[<dir>].hasTrustDialogAccepted write covers both prompts.
#
# Only three kinds of directory qualify; anything else is REFUSED (exit 3) and
# nothing is written:
#   (a) a linked git worktree strictly under <primary checkout>/.claude/worktrees/
#   (b) a path strictly under $HOME/.himmel/eval/
#   (c) the primary checkout of an adopter repo: its origin nwo is in
#       scripts/guardrails/himmel-adapters.json and its realpath is in the handover
#       registry (a sibling dir named like the adopter is in neither)
# Never $HOME, /, himmel's own primary checkout, or /tmp.
#
# The config file is the one the lane's claude reads: native -> ~/.claude.json,
# claudex/openrouter/deepseek -> ~/.claude-<lane dir>/.claude.json. It is shared
# by every live session, so the read-modify-write runs under a mkdir lock and
# commits by temp file + rename; other keys are preserved verbatim.
#
# Exit: 0 trusted (or already), 2 usage / missing dir / no node, 3 refused path,
# 4 config unreadable/unparseable (never clobbered) or write failed, 5 lock timeout.
# Callers treat non-zero as NON-FATAL: a pretrust problem must not block a launch.
set -uo pipefail

# shellcheck source=../../lib/git-clean.sh
. "$(dirname "$0")/../../lib/git-clean.sh"
git_env_scrub

lane="${1:-}"; dir="${2:-}"
if [ -z "$lane" ] || [ -z "$dir" ]; then
    echo "worker-pretrust: usage: worker-pretrust.sh <native|claudex|openrouter|deepseek> <dir>" >&2
    exit 2
fi
[ -d "$dir" ] || { echo "worker-pretrust: not a directory: $dir" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "worker-pretrust: node not on PATH" >&2; exit 2; }

abs="$(cd -P "$dir" 2>/dev/null && pwd -P && printf x)" || { echo "worker-pretrust: cannot resolve: $dir" >&2; exit 2; }
abs="${abs%x}"; abs="${abs%$'\n'}"
home="$(cd -P "${WORKER_SESSION_PRETRUST_HOME:-$HOME}" 2>/dev/null && pwd -P)" || { echo "worker-pretrust: cannot resolve HOME" >&2; exit 2; }

refuse() { echo "worker-pretrust: REFUSED $abs: $1" >&2; exit 3; }

case "$abs" in
    *$'\n'*|*/) refuse "path has a newline or ends in / (it would not round-trip as a projects key)" ;;
esac

ok=0
case "$abs/" in
    "$home/.himmel/eval/"?*) ok=1 ;;
esac
if [ "$ok" -eq 0 ]; then
    common="$(git -C "$abs" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    gitdir="$(git -C "$abs" rev-parse --path-format=absolute --git-dir 2>/dev/null)" || gitdir=""
    if [ -n "$common" ] && [ "$common" != "$gitdir" ]; then
        primary="$(cd -P "$common/.." 2>/dev/null && pwd -P)" || primary=""
        case "$abs/" in
            "$primary/.claude/worktrees/"?*) [ -n "$primary" ] && ok=1 ;;
        esac
    elif [ -n "$common" ]; then
        if bash "$(dirname "$0")/adopted-primary.sh" "$abs" >/dev/null 2>&1; then
            ok=1
        fi
    fi
fi
[ "$ok" -eq 1 ] || refuse "not a linked worktree under <primary>/.claude/worktrees/, a registered adopter's primary checkout, nor a path under \$HOME/.himmel/eval/"

case "$lane" in
    native) cfg="$home/.claude.json" ;;
    claudex) cfg="$home/.claude-codex/.claude.json" ;;
    openrouter) cfg="$home/.claude-openrouter/.claude.json" ;;
    deepseek) cfg="$home/.claude-deepseek/.claude.json" ;;
    *) echo "worker-pretrust: unknown lane: $lane" >&2; exit 2 ;;
esac
WORKER_SESSION_PRETRUST_KEY="${WORKER_SESSION_PRETRUST_KEY:-}"
WORKER_SESSION_PRETRUST_CONFIG="${WORKER_SESSION_PRETRUST_CONFIG:-}"
if [ -n "${WORKER_SESSION_PRETRUST_KEY}" ] && [ -z "${WORKER_SESSION_PRETRUST_CONFIG}" ]; then
    refuse "WORKER_SESSION_PRETRUST_KEY is honoured only together with WORKER_SESSION_PRETRUST_CONFIG"
fi
if [ -n "${WORKER_SESSION_PRETRUST_CONFIG}" ]; then
    case "$WORKER_SESSION_PRETRUST_CONFIG" in
        /*/.claude.json) cfg="$WORKER_SESSION_PRETRUST_CONFIG" ;;
        *) echo "worker-pretrust: WORKER_SESSION_PRETRUST_CONFIG must be an absolute path ending in /.claude.json" >&2; exit 2 ;;
    esac
    cfgdir="$(cd -P "$(dirname "$cfg")" 2>/dev/null && pwd -P)" || cfgdir=""
    [ -n "$cfgdir" ] || { echo "worker-pretrust: lane config dir absent (launcher not seeded yet): $(dirname "$cfg")" >&2; exit 4; }
    case "$cfgdir" in
        "$home"|"$home/.claude-codex"|"$home/.claude-openrouter"|"$home/.claude-deepseek"|"$home/.claude-glm"|"$home/.claude-routed") refuse "WORKER_SESSION_PRETRUST_CONFIG is a real lane config" ;;
    esac
    [ -O "$cfgdir" ] || refuse "WORKER_SESSION_PRETRUST_CONFIG dir is not owned by the current user"
    for f in "$cfg" "$cfg.lock" "$cfg.worker-pretrust.owner"; do
        [ ! -L "$f" ] || refuse "$f is a symlink (a jailed lane could point it outside the row)"
    done
fi
if [ -n "${WORKER_SESSION_PRETRUST_KEY}" ]; then
    case "$WORKER_SESSION_PRETRUST_KEY" in
        *$'\n'*|*/|*//*|*/./*|*/.|*/../*|*/..) refuse "WORKER_SESSION_PRETRUST_KEY has a newline, trailing /, empty or dot segment" ;;
        /*/.claude/worktrees/"${abs##*/}") abs="$WORKER_SESSION_PRETRUST_KEY" ;;
        *) refuse "WORKER_SESSION_PRETRUST_KEY must be <repo>/.claude/worktrees/${abs##*/}" ;;
    esac
fi
[ -d "$(dirname "$cfg")" ] || { echo "worker-pretrust: lane config dir absent (launcher not seeded yet): $(dirname "$cfg")" >&2; exit 4; }

lock="$cfg.lock"
owner="$cfg.worker-pretrust.owner"
mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
lock_reclaimable() {
    local m opid
    m="$(mtime_of "$lock")" || return 1
    [ -n "$m" ] && [ $(( $(date +%s) - m )) -gt 10 ] || return 1
    opid="$(cat "$owner" 2>/dev/null)"
    [ -n "$opid" ] && kill -0 "$opid" 2>/dev/null && return 1
    return 0
}
tries="${WORKER_SESSION_PRETRUST_LOCK_TRIES:-150}"
waited=0
# prim-ok: this is claude's own proper-lockfile mkdir protocol (mtime-refreshed, stale after 10 s) so we exclude a live claude; with_lock's flock/PID-file lock would not
until mkdir "$lock" 2>/dev/null; do
    if [ -d "$lock" ] && lock_reclaimable && rmdir "$lock" 2>/dev/null; then
        continue
    fi
    waited=$((waited + 1))
    [ "$waited" -le "$tries" ] || { echo "worker-pretrust: lock timeout: $lock" >&2; exit 5; }
    sleep 0.1
done
rm -f "$owner" 2>/dev/null
( set -C; echo "$$" > "$owner" ) 2>/dev/null || true
trap '[ "$(cat "$owner" 2>/dev/null)" = "$$" ] && { rm -f "$owner"; rmdir "$lock" 2>/dev/null; }; true' EXIT

WT_KEY="$abs" WT_CONFIG="$cfg" WT_SEAM="${WORKER_SESSION_PRETRUST_CONFIG:+1}" WT_IMPORTS="$([ "$lane" = deepseek ] && echo 1)" node -e '
const fs = require("fs");
const key = process.env.WT_KEY;
// A symlinked config is written THROUGH (the link stays); the rename targets the real file.
let p = process.env.WT_CONFIG;
// Seam mode: the jailed lane can swap the config for a symlink after bash checked it, so
// refuse a link here (lstat) and read through O_NOFOLLOW; the rename replaces a link, never follows it.
const seam = process.env.WT_SEAM === "1";
const refuseLink = () => { console.error("worker-pretrust: " + p + " is a symlink (seam mode) - refusing"); process.exit(3); };
try { if (seam && fs.lstatSync(p).isSymbolicLink()) refuseLink(); } catch (e) { if (e.code !== "ENOENT") throw e; }
// Seam mode never resolves the path (a second lstat or link resolution is itself a race window).
if (!seam) try { if (fs.lstatSync(p).isSymbolicLink()) p = fs.realpathSync(p); } catch (e) {
    if (e.code !== "ENOENT") { console.error("worker-pretrust: cannot resolve " + p + " (" + e.message + ")"); process.exit(4); }
    try { fs.lstatSync(p); console.error("worker-pretrust: " + p + " is a dangling symlink - refusing to write"); process.exit(4); } catch (_) {}
}
const obj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const sig = () => { try { const s = seam ? fs.lstatSync(p) : fs.statSync(p); return s.mtimeMs + ":" + s.size; } catch (_) { return "none"; } };
// Live claude sessions write this file without our lock, so re-check its
// mtime+size right before the rename and redo the read-modify-write if it moved.
for (let attempt = 0; attempt < 5; attempt++) {
    const before = sig();
    let j = {};
    let fmode = null;   // seam mode: mode of the file we actually opened (fstat), never an lstat that could see the 0777 of a link
    try {
        if (seam) {
            const rfd = fs.openSync(p, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
            try { fmode = fs.fstatSync(rfd).mode & 0o777; j = JSON.parse(fs.readFileSync(rfd, "utf8")); } finally { fs.closeSync(rfd); }
        } else j = JSON.parse(fs.readFileSync(p, "utf8"));
    } catch (e) {
        if (e.code === "ELOOP") refuseLink();
        if (e.code !== "ENOENT") {
            console.error("worker-pretrust: cannot use " + p + " (" + e.message + ") - refusing to overwrite");
            process.exit(4);
        }
    }
    if (!obj(j)) { console.error("worker-pretrust: " + p + " is not a JSON object - refusing to overwrite"); process.exit(4); }
    // A present-but-non-object projects / projects[key] is data we do not own: refuse, never overwrite.
    if (j.projects !== undefined && !obj(j.projects)) { console.error("worker-pretrust: " + p + " has a non-object projects - refusing to overwrite"); process.exit(4); }
    if (j.projects === undefined) j.projects = {};
    if (j.projects[key] !== undefined && !obj(j.projects[key])) { console.error("worker-pretrust: " + p + " has a non-object projects[" + key + "] - refusing to overwrite"); process.exit(4); }
    if (j.projects[key] === undefined) j.projects[key] = {};
    // the deepseek lane (its own config dir, never approved) also stops at the
    // "Allow external CLAUDE.md imports?" prompt, so its project key gets those two flags too.
    const imports = process.env.WT_IMPORTS === "1";
    const pk = j.projects[key];
    if (pk.hasTrustDialogAccepted === true && (!imports || (pk.hasClaudeMdExternalIncludesApproved === true && pk.hasClaudeMdExternalIncludesWarningShown === true))) process.exit(0);
    pk.hasTrustDialogAccepted = true;
    if (imports) { pk.hasClaudeMdExternalIncludesApproved = true; pk.hasClaudeMdExternalIncludesWarningShown = true; }
    const tmp = p + ".tmp-pretrust-" + process.pid;
    // Keep the mode as found (claude does the same); a new file gets the 0600 default claude uses.
    let mode = 0o600;
    if (seam) { if (fmode !== null) mode = fmode; } else try { mode = fs.statSync(p).mode & 0o777; } catch (_) {}
    try {
        // fchmod the fd we created (wx), not the path: a path can be swapped between calls.
        const wfd = fs.openSync(tmp, "wx", 0o600);
        try { fs.fchmodSync(wfd, mode); fs.writeFileSync(wfd, JSON.stringify(j, null, 2) + "\n"); } finally { fs.closeSync(wfd); }
        if (sig() !== before) { fs.unlinkSync(tmp); continue; }
        fs.renameSync(tmp, p);
        process.exit(0);
    } catch (e) {
        try { fs.unlinkSync(tmp); } catch (_) {}
        console.error("worker-pretrust: could not write " + p + ": " + e.message);
        process.exit(4);
    }
}
console.error("worker-pretrust: " + p + " kept changing under us - gave up without writing");
process.exit(4);
'
