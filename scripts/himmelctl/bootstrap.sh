#!/usr/bin/env bash
# scripts/himmelctl/bootstrap.sh: node-less bootstrap shim for himmelctl
# For a genuinely node-less clean machine: detect node
# absent, install node (+ bun on darwin: apt has no bun package, so linux
# gets node+npm and bun stays an optional post-bootstrap step) via the
# platform package manager (darwin: brew, linux: apt), then hand off to
# `node scripts/himmelctl/bin.js install`. Nothing else. himmelctl's own
# preflight covers every other hard-gate tool. Windows is unsupported.
#
# Usage:
#   bash scripts/himmelctl/bootstrap.sh [--dry-run] [--default-scope project|user]
#
# HIMMELCTL_REPO_ROOT overrides where bin.js is looked up (same seam bin.js
# itself honors) so a hermetic test can point the hand-off at a stub.

set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="${HIMMELCTL_REPO_ROOT:-$(cd -- "$script_dir/../.." && pwd)}"
bin_js="$repo_root/scripts/himmelctl/bin.js"

dry_run=0
default_scope=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1; shift ;;
    --default-scope)
      default_scope="${2:-}"
      case "$default_scope" in project|user) ;; *) echo "bootstrap: --default-scope must be project or user" >&2; exit 2 ;; esac
      shift 2
      ;;
    *) echo "bootstrap: unknown argument: $1" >&2; exit 2 ;;
  esac
done

handoff_args=(install)
rerun_args=""
if [ -n "$default_scope" ]; then
  handoff_args+=(--default-scope "$default_scope")
  rerun_args=" --default-scope $default_scope"
fi
handoff_cmd="node \"$bin_js\" ${handoff_args[*]}"

install_plan() {
  case "$(uname -s)" in
    Darwin) echo "brew install node bun" ;;
    *)      echo "sudo apt-get install -y nodejs npm" ;;
  esac
}

run_install() {
  case "$(uname -s)" in
    Darwin) brew install node bun ;;
    *)
      if ! command -v apt-get >/dev/null 2>&1; then
        echo "bootstrap: no apt-get on this host ($(uname -s) $(uname -r)) -- install Node.js >=18 manually (see https://nodejs.org), put it on PATH, then re-run bootstrap" >&2
        return 1
      fi
      sudo apt-get update && sudo apt-get install -y nodejs npm
      ;;
  esac
}

note_bun_optional() {
  case "$(uname -s)" in
    Darwin) : ;;
    *)      echo "bootstrap: bun not installed (optional -- needed later for qmd/telegram features; install from https://bun.sh)" ;;
  esac
}

if command -v node >/dev/null 2>&1; then
  echo "bootstrap: node found -- handing off to: $handoff_cmd"
  [ "$dry_run" -eq 1 ] && exit 0
  exec node "$bin_js" "${handoff_args[@]}"
fi

plan="$(install_plan)"
echo "bootstrap: node not found -- install plan: $plan"
echo "bootstrap: hand-off after install: $handoff_cmd"
[ "$dry_run" -eq 1 ] && exit 0

if ! run_install; then
  echo "bootstrap: node install failed" >&2
  exit 1
fi
note_bun_optional

if command -v node >/dev/null 2>&1; then
  echo "bootstrap: node installed -- handing off to: $handoff_cmd"
  exec node "$bin_js" "${handoff_args[@]}"
fi

echo "bootstrap: node installed but not resolvable in this shell -- open a new terminal and re-run: bash \"$script_dir/bootstrap.sh\"$rerun_args" >&2
exit 1
