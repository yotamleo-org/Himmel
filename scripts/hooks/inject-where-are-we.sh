#!/usr/bin/env bash
# inject-where-are-we.sh — SessionStart hook: inject the RELEVANT slice of the
# where-are-we ledger.
#
# A generative SessionStart SYNC, not a guard. It RENDERS synchronously from the
# existing ledger (no network → fast, within the hook timeout) and, when the
# ledger is stale, spawns a DETACHED background refresh (collect.mjs) so the NEXT
# session sees fresher data. Session start is therefore never blocked by network
# I/O. Relevance routing reuses the L1 contract (scripts/where-are-we/dock.mjs →
# query.mjs): on an active ticket-branch → that ticket's card; on main / detached
# HEAD / a Done-ticket branch → the global digest. NEVER randomly assigns a ticket.
#
# Gated by HIMMEL_WHERE_ARE_WE (must be set in the shell that LAUNCHED Claude —
# bypass convention per scripts/hooks/CLAUDE.md; a per-call prefix does NOT reach
# the hook). Default OFF (adopters see no change). Turn ON for us via .env:
#   HIMMEL_WHERE_ARE_WE=1
# Staleness threshold: HIMMEL_WHERE_ARE_WE_STALE_HOURS (default 6).
#
# This is ADVISORY injected context, not a permission change. It cannot widen
# what the hooks allow.
#
# Wiring (himmel-ops plugin hooks.json SessionStart, exec-if-exists) — editing
# .claude/settings.json directly is a HARD-vetoed self-mod, so this ships via the
# plugin like block-docker-privesc / block-merged-pr-commit.
#
# Test seams (used only by test-inject-where-are-we.sh):
#   WHERE_ARE_WE_STATE_DIR            override the state dir (default $root/.where-are-we)
#   HIMMEL_WHERE_ARE_WE_COLLECT_CMD   override the refresh command (default node collect.mjs)
#   WHERE_ARE_WE_BRANCH_OVERRIDE      override the branch handed to dock.mjs (default: git)

set -euo pipefail

trap 'exit 0' ERR

_wa_payload=""
if [ -t 0 ]; then :; else _wa_payload="$(cat 2>/dev/null || true)"; fi

if [ "${HIMMEL_LEAN_WORKER_SESSION:-}" = 1 ]; then
    exit 0
fi

_wa_root="${HIMMEL_REPO:-}"
if [ -z "$_wa_root" ]; then
    _wa_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel 2>/dev/null) || _wa_root=""
fi
[ -n "$_wa_root" ] || exit 0

if [ -f "$_wa_root/.env" ]; then
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/../lib/load-dotenv.sh"
    load_dotenv --root "$_wa_root" HIMMEL_WHERE_ARE_WE HIMMEL_WHERE_ARE_WE_STALE_HOURS || true
fi

_wa_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ""|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}
_wa_truthy "${HIMMEL_WHERE_ARE_WE:-}" || exit 0

# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/../lib/resolve-node.sh"
_wa_node="$(resolve_node)" || exit 0
_wa_prim=0
# shellcheck source=/dev/null
if { [ -r "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" ] && . "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh"; } 2>/dev/null; then _wa_prim=1; fi

_wa_dir="${WHERE_ARE_WE_STATE_DIR:-$_wa_root/.where-are-we}"
_wa_ledger="$_wa_dir/ledger.jsonl"
_wa_marker="$_wa_dir/.refreshed-at"
_wa_attempt="$_wa_dir/.refresh-started-at"
_wa_flag="$_wa_dir/.stale-flag"
mkdir -p "$_wa_dir" 2>/dev/null || exit 0

_wa_sess="${CLAUDE_PROJECT_DIR:-}"
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "inject-where-are-we.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
if [ -z "$_wa_sess" ] && [ -n "$_wa_payload" ]; then
    if command -v jq >/dev/null 2>&1; then
        _wa_sess="$(printf '%s' "$_wa_payload" | jq -r '.cwd // empty' 2>/dev/null || true)"
    else
        _wa_sess="$(printf '%s' "$_wa_payload" | sed -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)"
    fi
fi
[ -d "$_wa_sess" ] || _wa_sess="$_wa_root"
_wa_branch="${WHERE_ARE_WE_BRANCH_OVERRIDE:-$(git -C "$_wa_sess" branch --show-current 2>/dev/null || true)}"

_wa_out="$("$_wa_node" "$_wa_root/scripts/where-are-we/dock.mjs" \
    --ledger "$_wa_ledger" --marker "$_wa_marker" --branch "$_wa_branch" \
    --stale-hours "${HIMMEL_WHERE_ARE_WE_STALE_HOURS:-6}" \
    --stale-flag-file "$_wa_flag" 2>/dev/null || true)"

if [ -n "$_wa_out" ]; then
    _wa_first_h1=""
    while IFS= read -r _wa_line; do
        case "$_wa_line" in '# '*) _wa_first_h1="$_wa_line"; break ;; esac
    done <<<"$_wa_out"
    if [ "$_wa_first_h1" = '# Where are we' ]; then
        _wa_latest="$_wa_dir/latest.md"
        _wa_persisted=0
        if [ "$_wa_prim" = 1 ] && { [ ! -e "$_wa_latest" ] || [ -f "$_wa_latest" ]; }; then
            if printf '%s\n' "$_wa_out" | atomic_write "$_wa_latest" 2>/dev/null \
                && [ -f "$_wa_latest" ]; then
                _wa_persisted=1
            fi
        fi
        if [ "$_wa_persisted" = 1 ]; then
            _wa_head="${_wa_out%%$'\n'*}"
            printf '<system-reminder>\n%s — full digest not loaded (context-lean); full digest at %s\n</system-reminder>\n' \
                "$_wa_head" "$_wa_latest"
        else
            printf '<system-reminder>\n%s\n</system-reminder>\n' "$_wa_out"
        fi
    else
        printf '<system-reminder>\n%s\n</system-reminder>\n' "$_wa_out"
    fi
fi

if [ -f "$_wa_flag" ] && [ "$(cat "$_wa_flag" 2>/dev/null)" = 1 ]; then
    if _wa_retry="$("$_wa_node" -e 'const fs=require("fs"); const a=process.argv[1], lock=a+".claim";
const age=(p)=>{ try { return Date.now()-fs.statSync(p).mtimeMs; } catch (err) { if (err.code !== "ENOENT") throw err; return Infinity; } };
const take=()=>{ try { fs.mkdirSync(lock); return true; } catch (err) { if (err.code !== "EEXIST") throw err; return false; } };
let held=take();
if (!held && age(lock) >= 60000) { const old=lock+"."+process.pid; let free=true; try { fs.renameSync(lock, old); free=age(old) >= 60000; fs.rmdirSync(old); } catch (err) { if (err.code !== "ENOENT") throw err; } held=free && take(); }
if (!held) { process.stdout.write("0"); } else { try { if (age(a) >= 60000) { fs.closeSync(fs.openSync(a, "w")); process.stdout.write("1"); } else { process.stdout.write("0"); } } finally { try { fs.rmdirSync(lock); } catch (err) { if (err.code !== "ENOENT") throw err; } } }' "$_wa_attempt")" \
        && [ "$_wa_retry" = 1 ]; then
        if [ -n "${HIMMEL_WHERE_ARE_WE_COLLECT_CMD:-}" ]; then
            ( nohup bash -c "$HIMMEL_WHERE_ARE_WE_COLLECT_CMD" >/dev/null 2>&1 & ) || true
        else
            ( nohup "$_wa_node" "$_wa_root/scripts/where-are-we/collect.mjs" --ledger "$_wa_ledger" --marker "$_wa_marker" >/dev/null 2>&1 & ) || true  # t13b-ok: one-shot detached refresh of the where-are-we ledger at session start, not a loop, a timer or a service
        fi
    fi
fi
rm -f "$_wa_flag" 2>/dev/null || true

exit 0
