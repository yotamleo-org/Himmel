#!/usr/bin/env bash
# Promise: a new user-scope writer cannot land without being classed for unwire.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }

# shellcheck disable=SC2016
SHAPES='--scope[ =]user|settings_path user|-s +user|scope:-user|~/\.claude/settings\.json|\$HOME/\.claude/settings\.json|claude_config_dir[^|]*settings\.json'

NAMED_WRITERS='scripts/lib/graphify-bin.sh
scripts/hooks/guardrail-block.mjs
scripts/lib/wire-himmel-repo.sh
scripts/lib/wire-luna-vault.sh
scripts/lib/wire-handover-dir.sh
scripts/lib/wire-pretooluse-hooks.sh
scripts/lib/wire-statusline.sh'

classes_of() {
  local f="$1"
  case "$f" in
    scripts/lib/user-claude-md.sh|scripts/machine-setup/ubuntu.sh|scripts/lib/reconcile-rtk-hook.sh) echo user-kept ;;
  esac
  case "$f" in
    scripts/lib/self-heartbeat-settings.mjs|scripts/lib/launch-guard-p.mjs|scripts/lib/launch-guard-check.sh|scripts/config-ui/tool-inventory.ts|scripts/statusline/bin/statusline.sh|scripts/install/scan-duplicates.sh|scripts/claude-codex|scripts/t3/provider-instances.sh) echo read-only ;;
  esac
  case "$f" in
    scripts/vm/*|scripts/lib/vmsdk.py|scripts/eval/lane-quality/pilot-4869/sandbox.sh|scripts/hermes/parity-measure.py|scripts/release/tarball-vs-clone.sh|scripts/eval/mcp-tasks-probe/probe.sh|scripts/verify/t3-lifecycle-vm.sh|scripts/evidence/drivers/*) echo harness ;;
  esac
  case "$f" in
    scripts/eval/friction/friction.py|scripts/himmelctl/lib/graph-choices.js|scripts/himmelctl/lib/secrets-manifest.json|scripts/hooks/block-edit-live-settings.sh|scripts/hooks/check-hookspath.sh|scripts/hooks/guardrail-skip-in-himmel.js|scripts/hooks/inject-initiative.sh|scripts/lib/chokepoint-seam-guard.sh|scripts/machine-setup/full-plugin-enable.json|scripts/install/manifest.json|scripts/install/manifest-lint.mjs|marketplace/plugins/obsidian-triage/tools/vendor/hermes-guard/tools/skills_guard.py) echo text-only ;;
  esac
  case "$f" in
    scripts/uninstall.sh|scripts/machine-setup/uninstall-plugins.sh|scripts/cleanup/retire-map-program.mjs|scripts/lib/provenance.sh|scripts/lib/cadence-format.sh|scripts/lib/unwire-*.sh|scripts/himmelctl/lib/migrate-scopes.js|scripts/himmelctl/lib/install-engine.js) echo removal-and-record ;;
  esac
  case "$f" in
    scripts/himmel-update.sh|scripts/machine-setup/plugin-profile.sh|scripts/machine-setup/reconcile-enabled-plugins.sh|scripts/machine-setup/install-plugins.sh|scripts/lib/graphify-bin.sh) echo a29-retargeted ;;
  esac
  case "$f" in
    scripts/hooks/guardrail-block.mjs|scripts/himmel-doctor.sh) echo retired-in-s6 ;;
  esac
  case "$f" in
    scripts/setup.sh|scripts/adopt.sh|scripts/lib/wire-statusline.sh|scripts/lib/wire-himmel-repo.sh|scripts/lib/wire-luna-vault.sh|scripts/lib/wire-handover-dir.sh|scripts/lib/wire-pretooluse-hooks.sh|scripts/himmelctl/bin.js) echo transitional ;;
  esac
}

check_tree() {
  local tree="$1" hits rc=0 f n bad=0
  hits=$(git -C "$tree" grep -lE -e "$SHAPES" -- scripts marketplace .claude ':!**/test*' ':!**/fixtures/**' ':!**/*.test.*' ':!**/*.md') || rc=$?
  [ "$rc" -le 1 ] || { echo "git grep failed in $tree (rc=$rc)" >&2; return 2; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    n=$(classes_of "$f" | grep -c .)
    [ "$n" -eq 1 ] || { echo "$f: in $n classes, want exactly 1" >&2; bad=1; }
  done <<EOF
$hits
$NAMED_WRITERS
EOF
  return "$bad"
}

check_tree "$repo_root" || fail "a: an unclassed or doubly classed user-scope writer (class it, or retarget it)"
ok "a: every hit and every named writer is in exactly one class"

work=$(mktemp -d -t no-user-writers.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work"' EXIT
for shape in 'claude plugin enable x --scope user' 'claude mcp add -s user x -- x'; do
  rm -rf "$work/repo"
  mkdir -p "$work/repo/scripts" || fail "cannot create the fixture"
  git -C "$work/repo" init -q || fail "git init failed"
  printf '%s\n' "$shape" > "$work/repo/scripts/new-writer.sh"
  git -C "$work/repo" add . || fail "git add failed"
  out=$(check_tree "$work/repo" 2>&1) && fail "b: a new writer passes: $shape"
  grep -q '^scripts/new-writer.sh: in 0 classes' <<< "$out" || fail "b: the new writer is not named for '$shape': $out"
  ok "b: a new script is refused: $shape"
done

echo "PASS: test-user-scope-writers.sh"
