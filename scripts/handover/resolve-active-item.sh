#!/usr/bin/env bash
# scripts/handover/resolve-active-item.sh — resolve a branch's Jira ticket to its handover work-item directory.
# Exit: 0 item dir printed, 2 hard error or usage or help, 3 graceful skip.
set -uo pipefail

usage() {
  cat <<'EOF'
resolve-active-item.sh — resolve a branch's Jira ticket to its handover work-item directory.

Usage:
  resolve-active-item.sh [--branch <name>] [--cwd <dir>] [--repo-root <dir>]
  resolve-active-item.sh -h | --help

Options:
  --branch <name>    Branch name to extract the ticket key from (default:
                     current HEAD branch in --cwd).
  --cwd <dir>        Working directory for git discovery (default: .).
  --repo-root <dir>  Repository root to match in the registry (default: parent
                     of git common dir for --cwd).
  -h, --help         Show this help and exit 2 (nonzero so callers capturing
                     stdout never treat help text as an item directory).

Environment:
  HANDOVER_DIR       Handover root override (loaded via load-dotenv.sh / handover-path.sh).
  HANDOVER_REGISTRY  Registry JSON path (default: $HOME/.claude/handover/registry.json).

Exit codes:
  0  Matching handover item directory printed to stdout.
  2  Usage error, --help, helper load failure, unresolved handover root, or unreadable/corrupt registry.
  3  Graceful skip (not in a git repo, registry missing, repo not registered,
     no ticket key in branch, or no matching item directory).
EOF
}

cwd="." branch="" repo_root=""
while [ $# -gt 0 ]; do case "$1" in
  -h|--help) usage; exit 2;;
  --branch) branch="$2"; shift 2;;
  --cwd) cwd="$2"; shift 2;;
  --repo-root) repo_root="$2"; shift 2;;
  *) echo "resolve-active-item.sh: unknown arg $1" >&2; exit 2;;
esac; done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
if . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=/dev/null
. "$SCRIPT_DIR/../lib/handover-path.sh" || { echo "resolve-active-item.sh: cannot source handover-path.sh" >&2; exit 2; }
root="$(handover_root)" || { echo "resolve-active-item.sh: handover root unresolved" >&2; exit 2; }

if [ -z "$repo_root" ]; then
  gcd="$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || { echo "resolve-active-item.sh: not in a git repo" >&2; exit 3; }
  repo_root="$(dirname "$gcd")"
fi
canon(){ printf '%s' "$1" | tr '\134' '/' | sed 's:/*$::' | tr '[:upper:]' '[:lower:]'; }
rr_canon="$(canon "$repo_root")"

reg="${HANDOVER_REGISTRY:-$HOME/.claude/handover/registry.json}"
[ -f "$reg" ] || { echo "resolve-active-item.sh: registry not found ($reg)" >&2; exit 3; }
meta="$(REG="$reg" RR="$rr_canon" node -e '
  const fs=require("fs"), e=process.env;
  let j; try{ j=JSON.parse(fs.readFileSync(e.REG,"utf8")); }catch(err){ console.error("resolve-active-item.sh: registry parse error: "+err.message); process.exit(2); }
  const repos=(j&&j.repos)||{};
  for(const k of Object.keys(repos)){
    const p=String(repos[k].path||"").replace(/\\/g,"/").replace(/\/+$/,"").toLowerCase();
    if(p===e.RR){ process.stdout.write([repos[k].user||"",k,repos[k].jira_project||""].join("\t")); process.exit(0); }
  }
  process.exit(1);
')"; node_rc=$?
if [ "$node_rc" -eq 2 ]; then echo "resolve-active-item.sh: registry unreadable ($reg)" >&2; exit 2; fi
if [ "$node_rc" -ne 0 ]; then echo "resolve-active-item.sh: repo not registered ($repo_root)" >&2; exit 3; fi
user="${meta%%$'\t'*}"; rest="${meta#*$'\t'}"; bucket="${rest%%$'\t'*}"; jira="${rest#*$'\t'}"
[ -n "$jira" ] || jira="$bucket"

[ -n "$branch" ] || branch="$(git -C "$cwd" rev-parse --abbrev-ref HEAD 2>/dev/null)"
jira_lc="$(printf '%s' "$jira" | tr '[:upper:]' '[:lower:]')"
num="$(printf '%s' "$branch" | tr '[:upper:]' '[:lower:]' | sed -n "s/.*${jira_lc}-\([0-9][0-9]*\).*/\1/p" | head -n1)"
[ -n "$num" ] || { echo "resolve-active-item.sh: no $jira ticket in branch '$branch'" >&2; exit 3; }
ticket="$(printf '%s' "$jira" | tr '[:lower:]' '[:upper:]')-$num"

base="$root/$user/$bucket"
[ -d "$base" ] || base="$root/$user"
for pat in \
  "$base/standalones/$ticket-"* \
  "$base/epics/$ticket-"* \
  "$base"/epics/*/tasks/"$ticket-"* ; do
  for d in $pat; do
    [ -d "$d" ] || continue
    ( cd "$d" && pwd ); exit 0
  done
done
echo "resolve-active-item.sh: no handover item for $ticket" >&2
exit 3
