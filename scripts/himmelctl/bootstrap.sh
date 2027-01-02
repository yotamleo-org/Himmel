#!/usr/bin/env bash
# bootstrap.sh: starts `node scripts/himmelctl/bin.js install`; without node it names what to install, and stops. It installs nothing.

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
[ -z "$default_scope" ] || handoff_args+=(--default-scope "$default_scope")
[ "$dry_run" -eq 0 ] || handoff_args+=(--dry-run)

if command -v node >/dev/null 2>&1; then
  echo "bootstrap: node found -- handing off to: node \"$bin_js\" ${handoff_args[*]}"
  exec node "$bin_js" "${handoff_args[@]}"
fi

# shellcheck source=../lib/preflight-adopter.sh
# shellcheck disable=SC1091
. "$script_dir/../lib/preflight-adopter.sh"

absent=""
t3_there() {
  local place
  ! command -v t3 >/dev/null 2>&1 || return 0
  if [ -n "${T3CODE_HOME:-}" ]; then [ -e "$T3CODE_HOME" ]; return; fi
  for place in "$HOME/.t3" /Applications/T3\ Code*.app "$HOME"/Applications/T3\ Code*.app; do [ ! -e "$place" ] || return 0; done
  return 1
}
t3_there || absent="T3 Code (https://t3.codes), and "
git_from=https://git-scm.com/downloads
[ "$(uname -s)" != Darwin ] || git_from="xcode-select --install"
preflight_have git || absent="${absent}git ($git_from), and "
agent=0
for bin in claude codex agy gemini grok; do ! command -v "$bin" >/dev/null 2>&1 || agent=1; done
[ "$agent" -eq 1 ] || absent="${absent}an agent: Claude Code (https://claude.com/claude-code), Codex (https://developers.openai.com/codex/cli), Gemini (https://antigravity.google/product/antigravity-cli) or Grok (https://docs.x.ai/build/overview), and "

tools=""
for bin in jq python3 gitleaks shfmt; do preflight_have "$bin" || tools="$tools $bin"; done
if [ "$(uname -s)" = Darwin ]; then
  tools="node$tools"
  line="brew install $tools"
  command -v brew >/dev/null 2>&1 || line="Homebrew from https://brew.sh, then $line"
else
  tools="nodejs npm$tools"
  line="sudo apt-get install -y $tools"
  command -v apt-get >/dev/null 2>&1 || line="with the package manager of your computer"
fi
echo "bootstrap: Himmel needs T3 Code, git, at least one agent and a few programs. Nothing was installed. Install ${absent}$tools ($line); then open a new terminal and run the same command again." >&2
[ "$dry_run" -eq 1 ] || exit 1
