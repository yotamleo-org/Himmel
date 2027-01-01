#!/usr/bin/env bash
# bootstrap.sh: node-less bootstrap shim; when node is missing, installs it via brew (darwin, with bun) or apt (linux, no bun),
# then runs `node scripts/himmelctl/bin.js install`.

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

absent=""
command -v t3 >/dev/null 2>&1 || [ -e "${T3CODE_HOME:-$HOME/.t3}" ] || absent="T3 Code (https://t3.codes)"
command -v git >/dev/null 2>&1 || absent="${absent:+$absent, and }git (https://git-scm.com/downloads)"
agent=0
for bin in claude codex agy gemini grok; do ! command -v "$bin" >/dev/null 2>&1 || agent=1; done
[ "$agent" -eq 1 ] || absent="${absent:+$absent, and }an agent: Claude Code (https://claude.com/claude-code), Codex (https://developers.openai.com/codex/cli), Gemini (https://antigravity.google/product/antigravity-cli) or Grok (https://docs.x.ai/build/overview)"
[ ! -e "${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/state.json" ] || absent=""
[ -z "$absent" ] || echo "bootstrap: Himmel needs T3 Code, git and at least one agent. Nothing was installed. Install $absent; then open a new terminal and run the same command again." >&2
[ "$dry_run" -eq 1 ] && exit 0
[ -z "$absent" ] || exit 1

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
