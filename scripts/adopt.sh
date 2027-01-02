#!/usr/bin/env bash
# adopt.sh — one-click installer: bring the himmel harness and/or the luna
# vault scaffold into your own repo (project scope) or user scope, in one
# command. Consolidates the three à-la-carte paths (setup.sh base,
# install-plugins.sh, manual use-on-your-project copy, luna template) behind a
# single profile + scope choice. The à-la-carte paths stay available for
# partial installs.
#
# Usage:
#   bash adopt.sh --profile <core|luna|all> --scope <project|user> \
#                 [--target PATH] [--luna-target PATH] [--dry-run]
#
# Profiles (logical blocks):
#   core   Portable hooks (block-edit-on-main, block-read-secrets,
#          auto-approve-safe-bash) + guardrails lib + worktree commands
#          (worktree/clean/clean-garden) + the marketplace plugins/skills +
#          a requirements check. (NOT telegram/handover. Opt-in: --with-qmd, --with-jira, --with-guard-plugin.)
#   luna   The luna second-brain vault scaffold (templates/luna-second-brain).
#   all    core + luna.
#
# Scope (applies to the `core` profile):
#   project  Copy the portable scripts into <target>, wire the PreToolUse hooks
#            into <target>/.claude/settings.json, place git gates, then install
#            plugins --scope project.
#   user     Wire ~/.claude/settings.json hooks to reference THIS himmel clone,
#            place git gates, then install plugins --scope user (native Git
#            gates are copied).
#
# Flags:
#   --target PATH       Where core lands (project scope) / vault dir for
#                       `--profile luna`. Default: current directory.
#   --luna-target PATH  Vault dir when `--profile all`. Default: ~/Documents/luna.
#   --dry-run           Print actions instead of doing them.
#   --fill-env          Interactively fill the himmel clone's .env (creates it
#                       from .env.example if absent). Enter to skip a var.
#   --with-user-rules   Install generic working principles (core/all, user scope).
#   --with-qmd          Set up qmd search (core/all; needs bun). Off by default.
#   --with-jira         Build the Jira CLI (core/all). Off by default.
#   --with-guard-plugin Enable himmel-guard in the target's
#                       .claude/settings.local.json. Off by default; needs
#                       --scope project and a full core/all install. A "false"
#                       the user set there is left alone.
#   --skip-hooks        Do not place the git gate hooks (pre-commit, commit-msg,
#                       pre-push) in --target. On by default so a fresh adopt is
#                       gated from its first commit; mirrors uninstall.sh. A target
#                       with its own .pre-commit-config.yaml gets the framework
#                       hooks (config untouched); one without gets himmel's native
#                       gates with the core pack. Commits require gitleaks.
#   --only-hooks        Place the git gate hooks and nothing else:
#                       no settings wiring, plugins, marketplaces, CLAUDE.md,
#                       statusline or bundle. What `himmelctl ensure --items
#                       pre-commit-hooks` runs, so a hooks repair never
#                       re-adopts the whole user scope. Core profile only;
#                       not combinable with --skip-hooks.
#   --commit-install    Project scope on main/master: commit the installed files
#                       as the one allowed first commit (the git gates refuse
#                       every later commit on main), so worktrees cut from main
#                       carry scripts/. Without the flag an interactive run is
#                       asked; a non-interactive run prints the command instead.
#   --repair-matchers   Only widen the matcher of each himmel PreToolUse hook in
#                       the target's settings.json and settings.local.json to
#                       cover every tool it guards; nothing else is installed
#                       and adopter entries are left as they are.
#   --handover-mode <inline|external>
#                       Gate for wire_handover_dir_luna's env.HANDOVER_DIR write.
#                       external (default) wires it when a vault is scaffolded;
#                       inline leaves settings.json untouched, handover state stays
#                       in the repo-local handovers/ stub. The wizard passes
#                       answers.handover.mode; a direct run defaults to external.
#
# Idempotent: re-running adds nothing already present.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HIMMEL_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=scripts/lib/wire-pretooluse-hooks.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/wire-pretooluse-hooks.sh"

# shellcheck source=scripts/lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/qmd-bin.sh"

# shellcheck source=scripts/lib/preflight-adopter.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/preflight-adopter.sh"

# shellcheck source=scripts/lib/user-claude-md.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/user-claude-md.sh"

# shellcheck source=scripts/lib/provenance.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/provenance.sh"

# shellcheck source=scripts/lib/claude-version.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/claude-version.sh"

# shellcheck source=scripts/precommit-packs/canon.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/precommit-packs/canon.sh"

PROFILE="core"
SCOPE="project"
TARGET="$PWD"
LUNA_TARGET=""
LUNA_TARGET_SET=0
DRY_RUN=0
FILL_ENV=0
WITH_USER_RULES=0
WITH_QMD=0
QMD_READY=0
WITH_BUN=0
WITH_JIRA=0
WITH_GUARD_PLUGIN=0
SKIP_HOOKS=0
ONLY_HOOKS=0
COMMIT_INSTALL=0
REPAIR_MATCHERS=0
HANDOVER_MODE="external"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)        PROFILE="$2"; shift 2 ;;
    --scope)          SCOPE="$2"; shift 2 ;;
    --target)         TARGET="$2"; shift 2 ;;
    --luna-target)    LUNA_TARGET="$2"; LUNA_TARGET_SET=1; shift 2 ;;
    --dry-run)        DRY_RUN=1; shift ;;
    --fill-env)       FILL_ENV=1; shift ;;
    --with-user-rules) WITH_USER_RULES=1; shift ;;
    --with-qmd)       WITH_QMD=1; shift ;;
    --with-bun)       WITH_BUN=1; shift ;;
    --with-jira)      WITH_JIRA=1; shift ;;
    --with-guard-plugin) WITH_GUARD_PLUGIN=1; shift ;;
    --skip-hooks)     SKIP_HOOKS=1; shift ;;
    --only-hooks)     ONLY_HOOKS=1; shift ;;
    --commit-install) COMMIT_INSTALL=1; shift ;;
    --repair-matchers) REPAIR_MATCHERS=1; shift ;;
    --handover-mode)  HANDOVER_MODE="$2"; shift 2 ;;
    -h|--help)        sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'; exit 0 ;;
    *) echo "ERROR: unknown flag: $1" >&2; exit 2 ;;
  esac
done

case "$PROFILE" in core|luna|all) ;; *) echo "ERROR: invalid --profile: $PROFILE (expected core|luna|all)" >&2; exit 2 ;; esac
case "$SCOPE"   in project|user)  ;; *) echo "ERROR: invalid --scope: $SCOPE (expected project|user)" >&2; exit 2 ;; esac
if [[ "$WITH_USER_RULES" == 1 && ( "$SCOPE" != user || "$PROFILE" == luna || "$ONLY_HOOKS" == 1 || "$REPAIR_MATCHERS" == 1 ) ]]; then
  echo "ERROR: --with-user-rules requires --scope user and a full core or all install" >&2
  exit 2
fi
if [[ "$WITH_GUARD_PLUGIN" == 1 && ( "$SCOPE" != project || "$PROFILE" == luna || "$ONLY_HOOKS" == 1 || "$REPAIR_MATCHERS" == 1 ) ]]; then
  echo "ERROR: --with-guard-plugin requires --scope project and a full core or all install" >&2
  exit 2
fi
case "$HANDOVER_MODE" in inline|external) ;; *) echo "ERROR: invalid --handover-mode: $HANDOVER_MODE (expected inline|external)" >&2; exit 2 ;; esac
if [[ $ONLY_HOOKS -eq 1 ]]; then
  [[ $SKIP_HOOKS -eq 0 ]] || { echo "ERROR: --only-hooks and --skip-hooks contradict each other" >&2; exit 2; }
  [[ "$PROFILE" == "core" ]] || { echo "ERROR: --only-hooks applies to --profile core only (got: $PROFILE)" >&2; exit 2; }
fi
[ -n "$LUNA_TARGET" ] || LUNA_TARGET="$HOME/Documents/luna"

run() { if [[ $DRY_RUN -eq 1 ]]; then echo "DRY: $*"; else "$@"; fi; }

PORTABLE_FILES=(
  scripts/hooks/auto-approve-safe-bash.sh
  scripts/hooks/block-edit-on-main.sh
  scripts/hooks/block-read-secrets.sh
  scripts/hooks/lib/guard-unwrap.sh
  scripts/hooks/lib/shell-tokenize.sh
  scripts/lib/guard-empty-expansion.sh
  scripts/lib/bash-ast.sh
  scripts/hooks/lib/hook-jq.sh
  scripts/hooks/lib/project-check.sh
  scripts/hooks/lib/project-check.js
  scripts/hooks/lib/harness-tool-translate.js
  scripts/hooks/lib/harness-tool-map.json
  scripts/harnesses/registry.jq
  scripts/harnesses/harness.schema.json
  scripts/harnesses/claude.json
  scripts/harnesses/codex.json
  scripts/harnesses/antigravity.json
  scripts/harnesses/antigravity-checks.sh
  scripts/harnesses/grok.json
  scripts/harnesses/cursor.json
  scripts/hooks/check-commit-msg.sh
  scripts/lib/project-mode.sh
  scripts/lib/load-dotenv.sh
  scripts/hooks/check-worktree-isolation.sh
  scripts/hooks/check-push-target.sh
  scripts/hooks/check-no-force-push.sh
  scripts/guardrails/lib.sh
  scripts/guardrails/guard-gh.sh
  scripts/lib/py-armor.sh
  scripts/lib/forge.sh
  scripts/lib/forge-github.sh
  scripts/lib/coderabbit-trigger-ledger.sh
  scripts/lib/coderabbit-available.sh
  scripts/lib/branch-shipped.sh
  scripts/lib/worktree-inuse.sh
  scripts/lib/worktree-fresh-lock.sh
  scripts/lib/git-clean.sh
  scripts/check-ci.sh
  scripts/handover/merge-on-green.sh
  scripts/lib/check-pr-title.sh
  scripts/lib/ticket-id-internal.sh
  scripts/ci/ticket-id-internal-authors.txt
  scripts/chokepoints.json
  scripts/lib/check-ci-watch.sh
  scripts/lib/non-gating-contexts.sh
  scripts/lib/non-gating-contexts.txt
  scripts/lib/coderabbit-body-findings.sh
  scripts/lib/coderabbit-signal.sh
  scripts/lib/gh-ci-cache.sh
  scripts/lib/gh-graphql-budget.sh
  scripts/lib/gh-quota.sh
  scripts/lib/open-review-threads.sh
  scripts/lib/gh-read.sh
  scripts/lib/merge-block-alert.sh
  scripts/lib/required-checks.sh
  scripts/lib/review-ledger-evidence.sh
  scripts/hooks/block-unresolved-cr-merge.sh
  scripts/lib/review-merge-gate.sh
  scripts/lib/ci-green-gate.sh
  scripts/lib/go-gate.sh
  scripts/lib/nwo.sh
  scripts/lib/critics-config.sh
  scripts/lib/resolve-node.sh
  scripts/lib/user-slug.sh
  scripts/lib/forge-localgit.sh
  scripts/lib/forge-none.sh
  scripts/handover/critics.json
  scripts/lib/ticket-status.sh
  scripts/lib/merge-rows-effective.py
  scripts/lib/status-marker.sh
  scripts/lib/timeout-bin.sh
  scripts/lib/prim.sh
  scripts/lib/canon-path.sh
  scripts/lib/usage-preflight.sh
  scripts/lib/chokepoint-seam-guard.sh
  scripts/lib/usage-lift.sh
  scripts/lib/usage-cache-identity.sh
  scripts/lib/fleet-reservation-key.sh
  scripts/lib/handover-path.sh
  scripts/lib/himmel-tmp.sh
  scripts/lib/interaction-call.sh
  scripts/cr/anchor-handoff.sh
  scripts/cr/ledger-amend-auth.js
  scripts/cr/ledger-append.sh
  scripts/lib/station-id.cjs
  scripts/lib/model-family.cjs
  scripts/cr/cr-scores.sh
  scripts/cr/cr-tune.sh
  scripts/handover/cr-scores.sh
  scripts/handover/cr-tune.sh
  scripts/handover/standards-cadence.sh
  scripts/cr/known-findings.sh
  scripts/handover/known-findings.sh
  scripts/handover/known-findings.json
  scripts/cr/standards-cadence.sh
  scripts/handover/code-review.sh
  scripts/handover/record-review.sh
  scripts/handover/reader-models.tsv
  scripts/handover/measured-models.tsv
  scripts/handover/own-review.py
  .claude/commands/cr-scores.md
  .claude/commands/cr-tune.md
  .claude/commands/cr-learnings-refresh.md
  .claude/commands/afk-shift.md
  scripts/afk/build-plan.sh
  scripts/afk/self-heal.sh
  scripts/afk/stop-marker.sh
  scripts/afk/morning-report.sh
  scripts/afk/morning-report.default.tmpl
  scripts/afk/project-state.sh
  .claude/commands/stop.md
  scripts/clean-garden.sh
  scripts/worktree.sh
  scripts/clean.sh
  scripts/_new-worktree.sh
  scripts/worker-folder.sh
  scripts/lib/flock.sh
  scripts/lib/flock-fallback/flock
  scripts/lib/station-env.sh
  scripts/lib/seed-worktree-local.sh
  scripts/lib/workflow-guards.sh
  scripts/lib/policy.sh
  scripts/lib/policy.mjs
  scripts/lib/policy-home.cjs
  scripts/lib/config-seam-gate.sh
  scripts/guardrails/guards.json
  scripts/lib/flags.tsv
  scripts/lib/worktree-ceiling.sh
  scripts/lib/worktree-lookahead.py
  scripts/handover/resume.sh
  scripts/handover/resume-context.sh
  scripts/handover/bug.sh
  scripts/handover/set-handover-dir.sh
  scripts/handover/register-state.sh
  scripts/lib/env-append.sh
  .claude/commands/handover-resume.md
)

recorded_sha() {
  local path
  [[ -f "$(prov_ledger_path)" ]] || return 1
  path="$(_prov_abs_path "$1")" || return 1
  jq -R -r --arg path "$path" 'fromjson? | objects | select(.path == $path) | .post.sha // empty' "$(prov_ledger_path)" | tail -n 1
}

PROJECT_SKILL_FILES=(chief/SKILL.md chief/roles/builder.md chief/roles/reader.md chief/roles/judge.md chief/roles/helper.md chief/roles/designer.md)
RETIRED_SKILL_FILES=(lead/SKILL.md worker/SKILL.md reader/SKILL.md judge/SKILL.md)
RETIRED_GONE=()
project_skill_path() { echo "templates/project-skills/${1#.*/skills/}"; }
project_skill_source() { echo "$HIMMEL_ROOT/$(project_skill_path "$1")"; }
himmel_had_skill_text() {
  [[ " $(git -C "$HIMMEL_ROOT" log --format= --raw --no-abbrev --no-renames -- "$(project_skill_path "$1")" | awk '{printf "%s ", $4}')" == *" $2 "* ]]
}
skill_as_himmel_wrote_it() {
  local f="$TARGET/$1" sha
  cmp -s "$f" "$(project_skill_source "$1")" 2>/dev/null && return 0
  sha="$(recorded_sha "$f")" && [[ -n "$sha" && "$sha" == "$(prov_sha_file "$f")" ]] && return 0
  himmel_had_skill_text "$1" "$(git hash-object --no-filters "$f")"
}
plan_project_skills() {
  local name place f note=" Make it a folder and run the install again." places=()
  for place in .claude/skills .agents/skills; do
    if [[ ! -L "$TARGET/$place" && ! -L "$TARGET/${place%/*}" ]]; then
      places+=("$place")
      note=" If it leads to $place, the agents find them there. Otherwise make it a folder and run the install again."
    fi
  done
  for place in .claude/skills .agents/skills; do
    if [[ " ${places[*]:-} " == *" $place "* ]]; then continue; fi
    echo "  no skills placed through the link $place.$note"
  done
  [[ ${#places[@]} -gt 0 ]] || return 0
  for name in "${PROJECT_SKILL_FILES[@]}"; do
    for place in "${places[@]}"; do
      f="$place/$name"
      if [[ -L "$TARGET/$place/${name%%/*}" || -L "$TARGET/${f%/*}" || -L "$TARGET/$f" ]] \
        || { [[ -e "$TARGET/$f" ]] && ! skill_as_himmel_wrote_it "$f"; }; then
        echo "  kept $f: it is your own or you changed it, so Himmel's file of that name is not placed there. To get Himmel's, delete the file and run the install again."
      else
        PORTABLE_FILES+=("$f")
      fi
    done
  done
  for name in "${RETIRED_SKILL_FILES[@]}"; do
    for place in "${places[@]}"; do retire_project_skill "$place/$name"; done
  done
}
retire_project_skill() {
  local f="$1" dir="$TARGET/${1%/*}" blob
  if [[ -L "$dir" || -L "$TARGET/$f" ]]; then return 0; fi
  if [[ ! -e "$TARGET/$f" ]]; then
    if blob="$(git -C "$TARGET" rev-parse -q --verify "HEAD:$f" 2>/dev/null)" && himmel_had_skill_text "$f" "$blob"; then RETIRED_GONE+=("$f"); fi
  elif skill_as_himmel_wrote_it "$f"; then
    run rm -f "$TARGET/$f" || return 1
    if [[ $DRY_RUN -eq 0 ]]; then rmdir "$dir" 2>/dev/null || true; fi
    RETIRED_GONE+=("$f")
    echo "  took out $f: the skill chief has its text now"
  elif [[ -n "$(recorded_sha "$TARGET/$f")" ]]; then
    echo "  kept $f: you changed it. Himmel no longer uses it; the skill chief has its text now."
  fi
}

CODEX_FILES=(
  .codex/run-hook.sh
  .codex/codex-hook-adapter.sh
  .codex/verify-hooks.js
)
CODEX_HOOKS=.codex/hooks.json
CODEX_STATE=missing

plan_codex() {
  local f="$TARGET/$CODEX_HOOKS"
  [[ ! "$TARGET" -ef "$HIMMEL_ROOT" ]] || return 0
  [[ -d "$TARGET/.codex" ]] || command -v codex >/dev/null 2>&1 || return 0
  if [[ "${NODE_AVAILABLE:-1}" -eq 0 ]]; then
    CODEX_STATE=no-node
  elif [[ -L "$TARGET/.codex" || -L "$f" ]] || { [[ -e "$f" ]] && ! jq -es 'length <= 1 and all(.[]; type == "object"
      and ((.hooks // {}) | type == "object") and ((.hooks.PreToolUse // []) | type == "array"))' "$f" >/dev/null 2>&1; }; then
    CODEX_STATE=unreadable
  else
    CODEX_STATE=ready
    PORTABLE_FILES+=("${CODEX_FILES[@]}")
    SHARED_FILES+=("$CODEX_HOOKS")
    WRITTEN_FILES+=("$CODEX_HOOKS")
  fi
}

place_codex_hooks() {
  local hooks="$TARGET/$CODEX_HOOKS" f absent=0
  for f in ${COPY_REFUSED[@]+"${COPY_REFUSED[@]}"}; do [[ "$f" != .codex/* ]] || return 1; done
  [[ -e "$hooks" ]] || absent=1
  wire_codex_hooks "$hooks" "$DRY_RUN" || return 1
  [[ $absent -eq 1 && $DRY_RUN -eq 0 ]] || return 0
  prov_record create file "$hooks" --scope project --class code --row project-settings \
    --writer adopt.sh --pre-absent --post-file "$hooks" \
    || echo "  warning: provenance record failed for $hooks" >&2
}

ANTIGRAVITY_HOOKS=.agents/hooks.json
ANTIGRAVITY_STATE=failed

plan_antigravity() {
  local f="$TARGET/$ANTIGRAVITY_HOOKS"
  [[ ! "$TARGET" -ef "$HIMMEL_ROOT" ]] || return 0
  if [[ -L "$TARGET/.agents" || -L "$f" ]] \
    || { [[ -e "$f" ]] && ! { [[ -f "$f" ]] && jq -es 'length == 1 and (.[0] | type == "object")' "$f" >/dev/null 2>&1; }; }; then
    ANTIGRAVITY_STATE=unreadable
  else
    ANTIGRAVITY_STATE=ready
    SHARED_FILES+=("$ANTIGRAVITY_HOOKS")
    WRITTEN_FILES+=("$ANTIGRAVITY_HOOKS")
  fi
}

place_antigravity_hooks() {
  local hooks="$TARGET/$ANTIGRAVITY_HOOKS" f absent=0 made
  for f in ${COPY_REFUSED[@]+"${COPY_REFUSED[@]}"}; do [[ "$f" != scripts/harnesses/antigravity* ]] || return 1; done
  [[ -e "$hooks" ]] || absent=1
  made=$(made_dirs_json "$hooks") || return 1
  wire_antigravity_hooks "$hooks" "$DRY_RUN" || return 1
  [[ $absent -eq 1 && $DRY_RUN -eq 0 ]] || return 0
  prov_record create file "$hooks" --scope project --class code --row project-settings \
    --writer adopt.sh --pre-absent --post-file "$hooks" --field "made_dirs=$made" \
    || echo "  warning: provenance record failed for $hooks" >&2
}

claude_checks_placed() {
  [[ $DRY_RUN -eq 0 ]] || return 0
  jq -e '[.hooks.PreToolUse[]?.hooks[]?.command // empty | select(contains("/scripts/hooks/lib/project-check.sh"))] | length >= 3' \
    "$TARGET/.claude/settings.json" >/dev/null 2>&1
}

say_agent_checks() {
  local note="" none="Codex: this install set up no checks"
  [[ ! "$TARGET" -ef "$HIMMEL_ROOT" ]] || return 0
  [[ $DRY_RUN -eq 0 ]] || note=" after a real install"
  echo "──── Which agents are checked in this project$note ────"
  echo "Checked before an agent acts: reading a secrets file, editing files while the project is on its main branch, and merging a pull request with open review comments."
  echo "Only with Claude Code: harmless commands run without a question to you."
  if [[ "${CLAUDE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "Claude Code: checks are in place, but Claude Code was not found on this computer."
  else
    echo "Claude Code: checks are on."
  fi
  case "$CODEX_STATE" in
    ready) echo "Codex: checks are in place. Open codex in this folder once, type /hooks and approve them; until then Codex runs without them." ;;
    missing) echo "$none, because Codex was not found. Once you have Codex, run this install again." ;;
    no-node) echo "$none, because they need Node.js. Install Node.js and run this install again." ;;
    unreadable) echo "$none, because $CODEX_HOOKS or its folder is a link, or it is not a valid hook file. It was left as it is; fix it and run this install again." ;;
    *) echo "$none, because a step failed (see above). Run this install again." ;;
  esac
  case "$ANTIGRAVITY_STATE" in
    ready) echo "Antigravity: checks are in place, except the one before a merge." ;;
    unreadable) echo "Antigravity: this install set up no checks, because $ANTIGRAVITY_HOOKS is a link or not a valid hook file. It was left as it is; fix it and run this install again." ;;
    *) echo "Antigravity: this install set up no checks, because a step failed (see above). Run this install again." ;;
  esac
  if ! claude_checks_placed; then
    echo "Grok Build: this install set up no checks, because a step failed (see above). Run this install again."
  elif [[ "${NODE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "Grok Build: the checks need Node.js. Until you install it, they refuse its calls in T3 Code threads with full access."
  else
    echo "Grok Build: checks are on in T3 Code threads with full access. With less access T3 Code does not start them."
  fi
  echo "Copilot: the installer sets up no Himmel checks for it; the git hooks still check every commit."
}

seed_merge_trust_paths() {
  local dest="$TARGET/scripts/ci/ci-trust-paths.txt"
  [[ -e "$dest" || -L "$dest" ]] && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: seed merge-gate trust paths in $dest (only if absent)"
    return 0
  fi
  if ! copy_dir_inside_target "$(dirname "$dest")"; then
    echo "  not seeded scripts/ci/ci-trust-paths.txt (its folder is a symlink that leads outside the target; nothing written through it)" >&2
    COPY_REFUSED+=("scripts/ci/ci-trust-paths.txt")
    return 0
  fi
  local made; made=$(made_dirs_json "$dest" 2>/dev/null) || made='[]'
  mkdir -p "$(dirname "$dest")"
  local core="$HIMMEL_ROOT/scripts/ci/ci-trust-paths-core.txt" lines
  lines=$(grep -Ev '^(#|$)' "$core") || {
    echo "  error: cannot read the core trust list $core" >&2
    return 1
  }
  (set -C; printf '%s\n' "$lines" > "$dest") || {
    echo "  error: cannot seed $dest" >&2
    return 1
  }
  will_hold scripts/ci/ci-trust-paths.txt <<< "$lines"
  prov_record create file "$dest" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-absent --post-file "$dest" --field "made_dirs=$made" \
    || echo "  warning: provenance record failed for $dest (uninstall will keep it)" >&2
}

CLAUDE_ONLY_CRITICS_MARKER='"_generated": "adopt.sh found no codex CLI'
claude_only_critics() {
  local row; row=$(claude_critic_row) || return 1
  cat <<JSON
{
  "_generated": "adopt.sh found no codex CLI, so this project reviews with Claude alone. Delete this file once codex is installed to make codex a hard, required reviewer again.",
  "panel": [
    { "slug": "codex", "mode": "best-effort", "required": false },
    $row
  ]
}
JSON
}

codex_again_critics() {
  printf '{\n  %s at first. Codex is here now, so this file changes nothing and you may delete it.",\n  "panel": []\n}\n' "$CLAUDE_ONLY_CRITICS_MARKER"
}

replace_seeded_critics() {
  local dest="$1" content="$2" kept="$3" done_line="$4" sha before built
  if ! sha="$(recorded_sha "$dest")" || [[ -z "$sha" || "$sha" != "$(prov_sha_file "$dest")" ]]; then
    echo "  kept scripts/cr/critics.local.json: $kept"
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: write $dest anew ($done_line)"
    return 0
  fi
  before="$(mktemp -t adopt-critics.XXXXXX)" && cp -p "$dest" "$before" || return 1
  built="$(mktemp "$dest.XXXXXX")" || { rm -f "$before"; return 1; }
  cp -p "$dest" "$built" || { rm -f "$before" "$built"; return 1; }
  if ! "$content" > "$built"; then
    rm -f "$before" "$built"
    echo "  warning: kept scripts/cr/critics.local.json, because route.mjs gave no model for kind judge" >&2
    return 0
  fi
  if [[ "$sha" != "$(prov_sha_file "$dest")" ]] || ! mv "$built" "$dest"; then
    rm -f "$before" "$built"
    echo "  kept scripts/cr/critics.local.json: it was changed during this install. Run the install again."
    return 0
  fi
  wrote scripts/cr/critics.local.json
  echo "  scripts/cr/critics.local.json: $done_line"
  prov_record replace file "$dest" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$before" --post-file "$dest" \
    || echo "  warning: provenance record failed for $dest (uninstall will keep it)" >&2
  rm -f "$before"
}

seed_claude_only_critics() {
  local dest="$TARGET/scripts/cr/critics.local.json" codex=0
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  ! command -v codex >/dev/null 2>&1 || codex=1
  if [[ -f "$dest" && ! -L "$dest" ]] && { seeded_critics || [[ -n "$(recorded_sha "$dest")" ]]; }; then
    if [[ $codex -eq 1 ]] && jq -e '.panel | length > 0' "$dest" >/dev/null 2>&1; then
      replace_seeded_critics "$dest" codex_again_critics \
        "it was written when this project had no codex CLI, but not in this form by an install on this computer and in this folder. Delete it if Codex should review here." \
        "codex is here now, so it is a required reviewer again"
      return
    fi
    if [[ $codex -eq 0 ]] && jq -e '.panel == []' "$dest" >/dev/null 2>&1; then
      replace_seeded_critics "$dest" claude_only_critics \
        "it asks for a Codex review, and there is no codex CLI here. Delete it and run the install again if this project should review with Claude alone." \
        "no codex CLI found any more, so this project reviews with Claude alone"
      return
    fi
  fi
  [[ -e "$dest" || -L "$dest" || $codex -eq 1 ]] && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: seed the Claude-only reviewer overlay in $dest (no codex CLI on PATH, only if absent)"
    return 0
  fi
  if ! copy_dir_inside_target "$(dirname "$dest")"; then
    echo "  not seeded scripts/cr/critics.local.json (its folder is a symlink that leads outside the target; nothing written through it)" >&2
    COPY_REFUSED+=("scripts/cr/critics.local.json")
    return 0
  fi
  local list; list=$(claude_only_critics) || { echo "  warning: route.mjs gave no model for kind judge, so no Claude-only reviewer overlay was seeded in $dest" >&2; return 0; }
  local made; made=$(made_dirs_json "$dest" 2>/dev/null) || made='[]'
  (set -C; mkdir -p "$(dirname "$dest")" && printf '%s\n' "$list" > "$dest") || {
    echo "  error: cannot seed $dest" >&2
    return 1
  }
  wrote scripts/cr/critics.local.json
  echo "  scripts/cr/critics.local.json: Claude-only reviewer overlay (no codex CLI found)"
  prov_record create file "$dest" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-absent --post-file "$dest" --field "made_dirs=$made" \
    || echo "  warning: provenance record failed for $dest (uninstall will keep it)" >&2
}

wire_merge_gate() {
  local settings="$TARGET/.claude/settings.json" base before merged specs rows container_created="$1"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: merge unresolved-review PreToolUse hook into $settings"
    return 0
  fi
  before="$(file_hash .claude/settings.json)"
  # read-sink-ok: fixed adopter settings path under the operator-selected target, merged in place.
  base="$(cat "$settings")"
  find_others_edits .claude/settings.json
  # shellcheck disable=SC2016
  specs=$(wire_chain_specs '$CLAUDE_PROJECT_DIR' | jq -c --arg gate "$WIRE_MERGE_GATE_NAME" 'map(select(.name == $gate))')
  merged="$(printf '%s' "$base" | jq --argjson specs "$specs" "$WIRE_PRETOOLUSE_MERGE_JQ")" || return 1
  replace_settings "$before" <<< "$merged" || return 1
  # shellcheck disable=SC2016
  rows=$(jq -c --argjson pre "$base" --argjson cc "$container_created" '
    .hooks.PreToolUse[] | select(any(.hooks[]; .command | contains("scripts/hooks/block-unresolved-cr-merge.sh"))) as $post
    | ($pre.hooks.PreToolUse | map(select(.matcher == $post.matcher and any(.hooks[]; .command | contains("scripts/hooks/block-unresolved-cr-merge.sh")))) | .[0]) as $old
    | {pre:$old, post:$post, cc:$cc, op:(if $old == null then "insert" elif $old == $post then "noop" else "replace" end)}
  ' "$settings")
  _wire_hooks_record "$settings" /hooks/PreToolUse "$rows" \
    || echo "  warning: merge-gate provenance record failed (the hook is wired; uninstall will keep it)" >&2
}

require_commands() {
  local missing=() t
  for t in "$@"; do
    preflight_have "$t" || missing+=("$t")
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "ERROR: missing required tools: ${missing[*]}" >&2
    case "$(uname -s) ${missing[*]} " in Darwin*" git "* | Darwin*" python3 "*) echo "  git and python3 come with: xcode-select --install" >&2 ;; esac
    echo "  see $HIMMEL_ROOT/docs/setup/new-machine.md (Required environment)" >&2
    exit 1
  fi
}

require_tools() {
  require_commands bash git jq python3
  if ! command -v claude >/dev/null 2>&1; then
    CLAUDE_AVAILABLE=0
    echo "WARN: 'claude' not found — installing the harness-agnostic core only;" >&2
    echo "      skipping the Claude plugin-install step (Codex-only adopter is fine)." >&2
  fi
  if [[ $WITH_QMD -eq 1 && $WITH_BUN -eq 1 ]] && ! command -v bun >/dev/null 2>&1; then
    if [[ $DRY_RUN -eq 1 ]]; then
      echo "DRY: install Bun into ${BUN_INSTALL:-$HOME/.bun} (no sudo)"
    else
      # shellcheck source=scripts/lib/bun-install.sh
      # shellcheck disable=SC1091
      . "$SCRIPT_DIR/lib/bun-install.sh"
      install_pinned_bun "$HIMMEL_ROOT" || echo "WARN: Bun could not be installed." >&2
    fi
  fi
  if ! command -v bun >/dev/null 2>&1 && [[ "$DRY_RUN$WITH_QMD$WITH_BUN" != 111 ]]; then
    BUN_AVAILABLE=0
    if [[ "$WITH_QMD" -eq 1 ]]; then
      echo "WARN: 'bun' not found — qmd search will be skipped;" >&2
      echo "      install: https://bun.sh (runs handover armed-resume, qmd search, the Telegram bridge, obsidian-triage tools)" >&2
    fi
  fi
  if ! command -v node >/dev/null 2>&1; then
    NODE_AVAILABLE=0
    echo "WARN: 'node' not found on PATH — skipping the standalone uninstall bundle." >&2
    echo "      $HIMMEL_ROOT/scripts/uninstall.sh still works. Code map hook pricing also needs Node.js." >&2
  fi
  local npm_gap=0
  if [[ "$PROFILE" != "core" || -f "$TARGET/.pre-commit-config.yaml" ]]; then
    preflight_check_uv_pipx     || true
  fi
  preflight_check_npm_invocable || npm_gap=1
  preflight_check_jira_dist     || true
  if [[ "$npm_gap" -eq 1 && "${BUN_AVAILABLE:-1}" -eq 0 ]]; then
    echo "ERROR: 'node' found but 'npm' is missing (Ubuntu's nodejs ships without npm) and 'bun' is absent — no JS package manager." >&2
    echo "  Install bun (works for all himmel builds): https://bun.sh" >&2
    echo "  OR Node + npm via NodeSource: https://github.com/nodesource/distributions" >&2
    exit 1
  fi
}

COPY_REFUSED=()
COPY_SRC=""
made_dirs_json() {
  local d; d=$(dirname "$1")
  { while [[ "$d" == "$TARGET"/* && ! -e "$d" ]]; do printf '%s\n' "${d#"$TARGET"/}"; d=$(dirname "$d"); done; } \
    | jq -Rsc 'split("\n") | map(select(. != ""))'
}

copy_dir_inside_target() {
  local d="$1" root got
  [ -d "$TARGET" ] || return 0
  root="$(CDPATH='' cd -P -- "$TARGET" && pwd -P)" || return 1
  while [ ! -e "$d" ] && [ ! -L "$d" ]; do d="$(dirname "$d")"; done
  [ -d "$d" ] || [ -L "$d" ] || return 0
  got="$(CDPATH='' cd -P -- "$d" 2>/dev/null && pwd -P)" || return 1
  case "$got/" in "${root%/}/"*) return 0 ;; esac
  return 1
}

copy_new_mode() { printf '%o' "$((0$(_prov_mode "$1") & ~$(umask)))"; }

copy_publish() {
  local src="$1" dest="$2" exec="${3:-}" keep="${4:-}" base="${2##*/}"
  (
    root="$(CDPATH='' cd -P -- "$TARGET" && pwd -P)" || exit 1
    case "$src" in /*) ;; *) src="$PWD/$src" ;; esac
    CDPATH='' cd -P -- "$(dirname "$dest")" || exit 1
    case "$(pwd -P)/" in "${root%/}/"*) ;; *) exit 1 ;; esac
    t="$(mktemp ./.adopt-new.XXXXXX)" || exit 1  # prim-ok: the mode is set on the staged file before the rename
    trap 'rm -f -- "$t"' EXIT
    if [ -n "$keep" ]; then
      cp -p "$src" "$t" || exit 1
    elif [ -f "./$base" ]; then
      cp -p "./$base" "$t" && cp "$src" "$t" || exit 1
    else
      cp "$src" "$t" && chmod "$(copy_new_mode "$src")" "$t" || exit 1
    fi
    [ -z "$exec" ] || chmod +x "$t" || exit 1
    [ ! -L "./$base" ] && [ ! -d "./$base" ] || exit 1
    mv -f -- "$t" "./$base"
  )
}

COPY_NOTED=""
copy_recorded() {
  local f="$1" exec="${2:-}" dest="$TARGET/$1" snap="" tmp="" op=create bk=""
  local -a pre=(--pre-absent)
  if ! copy_dir_inside_target "$(dirname "$dest")"; then
    echo "  not replaced $f (its folder is a symlink that leads outside the target; nothing written through it)" >&2
    COPY_REFUSED+=("$f")
    return 0
  fi
  local made; made=$(made_dirs_json "$dest" 2>/dev/null) || made='[]'
  run mkdir -p "$(dirname "$dest")" || return 1
  if [ -L "$dest" ]; then
    echo "  not replaced $f (the destination is a symlink; left untouched, nothing written through it)" >&2
    COPY_REFUSED+=("$f")
    return 0
  fi
  if [ -f "$dest" ]; then
    op=replace
    if [[ $DRY_RUN -eq 1 ]]; then
      snap="$dest"
    elif tmp="$(mktemp "${TMPDIR:-/tmp}/adopt-copy.XXXXXX")" && cp -p "$dest" "$tmp"; then
      snap="$tmp"
    else
      rm -f "$tmp"
      echo "  not replaced $f (cannot back up the existing file; left untouched)" >&2
      COPY_REFUSED+=("$f")
      return 0
    fi
    pre=(--pre-file "$snap" --backup)
  fi
  local src="${COPY_SRC:-$HIMMEL_ROOT/$f}" copied=0
  if [[ $DRY_RUN -eq 1 ]]; then
    run cp "$src" "$dest"
    if [ -n "$exec" ]; then run chmod +x "$dest"; fi
    [ "$op" = replace ] || echo "  would add $f"
  else
    copy_publish "$src" "$dest" "$exec" || copied=1
  fi
  if [ "$copied" -ne 0 ]; then
    rm -f "$tmp"
    [ "$op" = replace ] || return 1
    echo "  not replaced $f (the copy failed; the original is untouched)" >&2
    COPY_REFUSED+=("$f")
    return 0
  fi
  if [ -n "$tmp" ] && cmp -s "$tmp" "$dest" && [ "$(_prov_mode "$tmp")" = "$(_prov_mode "$dest")" ]; then
    op=noop; pre=(--pre-file "$snap")
  fi
  if ! { prov_record "$op" file "$dest" --scope project --class code --row adopter-scripts \
      --writer adopt.sh "${pre[@]}" --post-file "$dest" --field "made_dirs=$made" \
      && COPY_NOTED=1; }; then
    if [ "$op" = replace ] && [ -n "$tmp" ]; then
      if copy_publish "$tmp" "$dest" "" keep; then
        echo "  not replaced $f (the backup could not be recorded; original restored)" >&2
      else
        echo "  ERROR: $f was overwritten and could not be restored; your original is kept at $tmp" >&2
        tmp=""
      fi
      COPY_REFUSED+=("$f")
    else
      echo "  warning: provenance record failed for $f (the copy is in place; uninstall will keep it)" >&2
    fi
  elif [ "$op" = replace ]; then
    if [[ $DRY_RUN -eq 1 ]]; then
      copy_matches "$f" "$dest" || echo "  would replace $f (backed up to $(prov_dir)/provenance-backups/)"
    else
      phys="$(_prov_abs_path "$dest" 2>/dev/null || printf '%s' "$dest")"
      bk="$(jq -r --arg p "$phys" 'select(.kind=="file" and .path==$p) | .pre.backup // empty' "$(prov_ledger_path)" 2>/dev/null | tail -n 1)"
      echo "  replaced $f (backed up to ${bk:-unknown})"
    fi
  fi
  rm -f "$tmp"
  return 0
}

copy_refused_exit() {
  [ "${#COPY_REFUSED[@]}" -eq 0 ] && return 0
  echo "ERROR: ${#COPY_REFUSED[@]} existing file(s) could not be replaced safely (no backup possible, or the destination or its folder is a symlink) and were left untouched:" >&2
  printf '  %s\n' "${COPY_REFUSED[@]}" >&2
  exit 1
}

EXEC_COPIES=()
copy_portable() {
  if [ "$TARGET" -ef "$HIMMEL_ROOT" ]; then
    echo "──── Portable core already in place (target is the himmel clone) — skipping copy ────"
    return 0
  fi
  echo "──── Copying portable core into $TARGET ────"
  plan_project_skills
  local f had
  for f in "${PORTABLE_FILES[@]}"; do
    had="$HIMMEL_ROOT/$f"; [[ ! -e "$TARGET/$f" ]] || had="$TARGET/$f"
    if [[ "$f" == *.sh || "$f" == scripts/lib/flock-fallback/flock || -x "$had" ]]; then EXEC_COPIES+=("$f"); fi
    case "$f" in
      scripts/lib/seed-worktree-local.sh) copy_seed_script "$f" ;;
      .*/skills/*) COPY_SRC="$(project_skill_source "$f")" copy_recorded "$f" ;;
      *.sh|scripts/lib/flock-fallback/flock) copy_recorded "$f" exec ;;
      *)    copy_recorded "$f" ;;
    esac
    [[ -z "$COPY_NOTED" ]] || prov_begin --writer adopt.sh --target "$TARGET" || true
    echo "  $f"
  done
}

render_seed_script() {
  local set
  set=$(bash "$HIMMEL_ROOT/scripts/lib/wire-pretooluse-hooks.sh" --print-hook-set) || return 1
  SEED_SET="$set" awk '/^SEED_HOOK_SET_JSON=/ { print "SEED_HOOK_SET_JSON=\047" ENVIRON["SEED_SET"] "\047"; next } { print }' \
    "$HIMMEL_ROOT/$1"
}

copy_source() {
  case "$1" in
    scripts/lib/seed-worktree-local.sh) render_seed_script "$1" ;;
    .*/skills/*) cat "$(project_skill_source "$1")" ;;
    *) cat "$HIMMEL_ROOT/$1" ;;
  esac
}
copy_matches() { copy_source "$1" | cmp -s - "$2"; }

copy_seed_script() {
  local f="$1" built rc=0
  if [[ $DRY_RUN -eq 1 ]]; then copy_recorded "$f" exec; return; fi
  built=$(mktemp -t adopt-seed.XXXXXX) || return 1
  if render_seed_script "$f" > "$built" && grep -q "^SEED_HOOK_SET_JSON='\[" "$built" && chmod +x "$built"; then
    COPY_SRC="$built" copy_recorded "$f" exec || rc=$?
  else
    echo "ERROR: cannot write the hook-set list into $f (no SEED_HOOK_SET_JSON line was rewritten)" >&2
    rc=1
  fi
  rm -f "$built"
  return "$rc"
}

git_common_dir() {
  ( CDPATH=''; cd "$1" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P )
}

reseed_worktrees() {
  [[ -e "$TARGET/.git" ]] || return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: seed the local keys into each worktree of $TARGET"
    return 0
  fi
  if [[ "${NODE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "  WARNING: node not found -- existing worktrees of $TARGET were not re-seeded; re-run adopt once node is installed" >&2
    return 0
  fi
  local list wt common
  common=$(git_common_dir "$TARGET") || return 0
  list=$(node "$HIMMEL_ROOT/scripts/himmelctl/lib/repo-facts.js" worktrees "$TARGET") || {
    echo "  WARNING: existing worktrees of $TARGET were not re-seeded" >&2
    return 0
  }
  local main_checkout="${list%%$'\n'*}"
  while IFS= read -r wt; do
    [[ -d "$wt" && ! "$wt" -ef "$TARGET" && ! "$wt" -ef "$main_checkout" ]] || continue
    if ! { [[ "$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null)" -ef "$wt" ]] && [[ "$(git_common_dir "$wt")" -ef "$common" ]]; }; then
      echo "  WARNING: $wt is listed but is not a worktree of $TARGET -- not seeded (git worktree prune)" >&2
      continue
    fi
    bash "$HIMMEL_ROOT/scripts/lib/seed-worktree-local.sh" "$TARGET" "$wt" \
      || echo "  WARNING: worktree $wt was not seeded (see above)" >&2
  done <<< "$list"
}

wire_local_trio() {
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  local node_p bash_p
  node_p="$(command -v node || true)"; bash_p="$(command -v bash || true)"
  if [[ "${NODE_AVAILABLE:-1}" -eq 0 || -z "$node_p" ]]; then
    echo "  WARNING: node not found -- the anchor guard trio is not in $TARGET/.claude/settings.local.json; re-run adopt once node is installed" >&2
    return 0
  fi
  wire_anchor_trio "$TARGET/.claude/settings.local.json" "$HIMMEL_ROOT" "$node_p" "$bash_p" "$DRY_RUN"
}

ensure_worktreeinclude() {
  [[ -e "$TARGET/.git" ]] || return 0
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  local f="$TARGET/.worktreeinclude" line=".claude/settings.local.json" op=create before=""
  local -a pre=(--pre-absent)
  [[ -f "$f" ]] && grep -qxF "$line" "$f" && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: append $line to $f"
    return 0
  fi
  if [[ -f "$f" ]]; then
    before="$(mktemp "${TMPDIR:-/tmp}/adopt-wtinclude.XXXXXX")" || return 1
    cp -p "$f" "$before" || { rm -f "$before"; return 1; }
    op=replace; pre=(--pre-file "$before" --backup)
    [[ -s "$f" && -n "$(tail -c1 "$f")" ]] && echo >> "$f"
  fi
  printf '%s\n' "$line" >> "$f"
  wrote .worktreeinclude
  prov_record "$op" file "$f" --scope project --class code --row adopter-scripts \
    --writer adopt.sh "${pre[@]}" --post-file "$f" \
    || echo "  warning: provenance record failed for $f (uninstall will keep it)" >&2
  [[ -n "$before" ]] && rm -f "$before"
  echo "  .worktreeinclude: added $line"
}

repair_matchers() {
  local shared="$TARGET/.claude/settings.json" local_f="$TARGET/.claude/settings.local.json" specs
  # shellcheck disable=SC2016
  specs=$(wire_chain_specs '$CLAUDE_PROJECT_DIR') || return 1
  repair_pretooluse_matchers "$shared" "$specs" "$DRY_RUN" || return 1
  specs=$(wire_trio_specs "$HIMMEL_ROOT" node bash) || return 1
  repair_pretooluse_matchers "$local_f" "$specs" "$DRY_RUN"
}

warn_unignored() {
  local line probe
  local -a open=()
  [[ -e "$TARGET/.git" && $DRY_RUN -eq 0 ]] || return 0
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  for line in "$@"; do
    probe="${line#/}"
    [[ "$probe" != */ ]] || probe="${probe}x"
    if git -C "$TARGET" ls-files --error-unmatch -- "$probe" >/dev/null 2>&1 \
      || ! git -C "$TARGET" check-ignore -q --no-index -- "$probe"; then
      open+=("$line")
    fi
  done
  [[ ${#open[@]} -gt 0 ]] || return 0
  echo "  WARNING: still not ignored: ${open[*]} -- git already tracks it, a rule in this project's .gitignore takes it back, or the line could not be written; do not commit these" >&2
}

write_git_exclude() {
  [[ -e "$TARGET/.git" ]] || return 0
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  local common f line
  local -a missing=()
  if ! common=$(git_common_dir "$TARGET"); then
    echo "  WARNING: no Git folder found for $TARGET -- add these to its exclude file yourself: $*" >&2
    return 0
  fi
  f="$common/info/exclude"
  for line in "$@"; do
    if ! { [[ -f "$f" ]] && grep -qxF -- "$line" "$f"; }; then missing+=("$line"); fi
  done
  [[ ${#missing[@]} -gt 0 ]] || return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: add ${missing[*]} to $f"
    return 0
  fi
  if [[ -L "$f" ]]; then
    echo "  WARNING: $f is a link, so it is left as it is -- add these yourself: ${missing[*]}" >&2
    return 0
  fi
  mkdir -p "$common/info" || return 1
  if [[ -s "$f" && -n "$(tail -c1 "$f")" ]]; then echo >> "$f" || return 1; fi
  printf '%s\n' '# BEGIN HIMMEL:exclude' "${missing[@]}" '# END HIMMEL:exclude' >> "$f" || return 1
  echo "  $f: added ${missing[*]}"
}

ensure_git_exclude() {
  local rc=0
  write_git_exclude "$@" || rc=1
  warn_unignored "$@"
  return "$rc"
}

PRE_EDITED=0
SHARED_FILES=(.gitignore .claude/settings.json scripts/ci/ci-trust-paths.txt .worktreeinclude)
WRITTEN_FILES=(.claude/settings.json .worktreeinclude scripts/ci/ci-trust-paths.txt scripts/cr/critics.local.json)
WRITTEN_HASHES=()
OTHERS_EDITS=()
STEP_FILE=""
STEP_KEEPS=""
STEP_HASHED=0
STEP_EXPECTS=""
modes_count() { [[ "$(git -C "$TARGET" config --type=bool core.fileMode)" != false ]]; }
file_mode() { if [[ -x "$TARGET/$1" ]] && modes_count; then echo 100755; else echo 100644; fi; }
file_hash() {
  local hash
  if [[ ! -f "$TARGET/$1" ]]; then echo absent; return 0; fi
  hash="$(git -C "$TARGET" hash-object -- "$1")" || hash=unreadable
  echo "$hash $(file_mode "$1")"
}
staged_hash() {
  local mode hash rest
  read -r mode hash rest < <(git -C "$TARGET" ls-files -s -- "$1") || { echo absent; return 0; }
  if [[ "$mode" == 100755 ]] && ! modes_count; then mode=100644; fi
  echo "$hash $mode"
}
edited_by_others() {
  [[ ${#OTHERS_EDITS[@]} -gt 0 ]] && [[ " ${OTHERS_EDITS[*]} " == *" $1 "* ]]
}
note_others_edit() { edited_by_others "$1" || OTHERS_EDITS+=("$1"); }
remember_written() {
  local i
  for i in "${!WRITTEN_FILES[@]}"; do
    if [[ $# -eq 0 || "${WRITTEN_FILES[i]}" == "$1" ]]; then WRITTEN_HASHES[i]="$(file_hash "${WRITTEN_FILES[i]}")"; fi
  done
}
find_others_edits() {
  local i
  [[ ${#WRITTEN_HASHES[@]} -gt 0 ]] || return 0
  for i in "${!WRITTEN_FILES[@]}"; do
    if [[ $# -eq 0 || "${WRITTEN_FILES[i]}" == "$1" ]] \
      && [[ "$(file_hash "${WRITTEN_FILES[i]}")" != "${WRITTEN_HASHES[i]}" ]]; then
      note_others_edit "${WRITTEN_FILES[i]}"
    fi
  done
}
settings_now() {
  local f="$TARGET/.claude/settings.json"
  if [[ -s "$f" ]]; then cat "$f"; else echo '{}'; fi
}
only_plugins_added() {
  local starter=false also=""
  [[ "$PROFILE" == core && ! "$TARGET" -ef "$HIMMEL_ROOT" ]] && starter=true
  [[ $WITH_GUARD_PLUGIN -eq 1 ]] && also=himmel-guard@himmel
  # shellcheck disable=SC2016
  jq -e -n --argjson starter "$starter" --arg also "$also" --slurpfile old <(printf '%s' "$1") --slurpfile new <(settings_now) --slurpfile himmel "$HIMMEL_ROOT/docs/setup/settings-template.json" '
    def plugins: .[0].enabledPlugins // {};
    ($old[0] | del(.enabledPlugins)) == ($new[0] | del(.enabledPlugins))
    and all(($old | plugins) + ($new | plugins) | keys[]; . as $name
      | ($old | plugins)[$name] == ($new | plugins)[$name]
        or (($new | plugins)[$name] == true
          and ($name == $also or (($himmel | plugins)[$name] == true
            and (($starter | not) or ($himmel[0].starterPlugins | index($name) != null))))))' >/dev/null 2>&1
}
wrote() {
  [[ "$STEP_FILE" == "$1" ]] || return 0
  remember_written "$1"
  STEP_HASHED=1
}
will_hold() {
  local i hash mode
  [[ "$STEP_FILE" == "$1" ]] || return 0
  hash="$(git -C "$TARGET" hash-object --path "$1" --stdin)" || hash=unreadable
  for i in "${!WRITTEN_FILES[@]}"; do
    [[ "${WRITTEN_FILES[i]}" == "$1" ]] || continue
    mode="${WRITTEN_HASHES[i]##* }"
    [[ "$mode" != absent ]] || mode=100644
    WRITTEN_HASHES[i]="$hash $mode"
  done
  STEP_HASHED=1
}
replace_settings() {
  local content staged
  content="$(cat)" || return 1
  STEP_HASHED=1
  staged="$(atomic_settings_stage "$TARGET/.claude/settings.json" <<< "$content")" || return 1
  if [[ "$(file_hash .claude/settings.json)" != "$1" ]]; then
    rm -f "$staged"
    note_others_edit .claude/settings.json
    echo "  WARNING: $TARGET/.claude/settings.json changed while the installer was about to rewrite it, so your version stays; run the install again" >&2
    return 1
  fi
  atomic_settings_commit "$staged" "$TARGET/.claude/settings.json" || return 1
  will_hold .claude/settings.json <<< "$content"
}
on_settings_copy() {
  local shared="$TARGET/.claude/settings.json" try arg rc=0
  local -a on_copy=()
  # shellcheck source=scripts/lib/prim.sh
  # shellcheck disable=SC1091
  try="$(. "$SCRIPT_DIR/lib/prim.sh" && tmpdir)" || return 1
  [[ ! -e "$shared" ]] || cp -p "$shared" "$try/settings.json" || { rm -rf "$try"; return 1; }
  for arg in "$@"; do
    [[ "$arg" != "$shared" ]] || arg="$try/settings.json"
    on_copy+=("$arg")
  done
  ( HIMMEL_PROVENANCE_DIR="$try/ledger" "${on_copy[@]}" ) >/dev/null || rc=1
  if [[ $rc -eq 0 && -f "$try/settings.json" ]]; then cat "$try/settings.json" || rc=1; fi
  rm -rf "$try"
  return "$rc"
}
rewrites_settings() {
  local before new
  before="$(file_hash .claude/settings.json)"
  new="$(on_settings_copy "$@")" || return 1
  find_others_edits .claude/settings.json
  replace_settings "$before" <<< "$new"
}
wires_settings() {
  local new
  if [[ $DRY_RUN -eq 1 ]]; then "$@"; return; fi
  if ! new="$(on_settings_copy "$@" 2>/dev/null)"; then
    new=""
    echo "  WARNING: this change to $TARGET/.claude/settings.json could not be tried on a copy first, so the file may be left out of the install commit" >&2
  fi
  find_others_edits .claude/settings.json
  STEP_HASHED=1; STEP_EXPECTS="$new"
  "$@"
  STEP_EXPECTS=""
  [[ -z "$new" ]] || will_hold .claude/settings.json <<< "$new"
}
holds_expected() {
  local hash
  [[ -n "$STEP_EXPECTS" ]] && hash="$(git -C "$TARGET" hash-object --path "$STEP_FILE" --stdin <<< "$STEP_EXPECTS")" && [[ "$(file_hash "$STEP_FILE")" == "$hash "* ]]
}
end_write() {
  [[ -n "$STEP_FILE" ]] || return 0
  if [[ $STEP_HASHED -ne 1 ]]; then
    remember_written "$STEP_FILE"
  elif holds_expected; then
    will_hold "$STEP_FILE" <<< "$STEP_EXPECTS"
  fi
  if [[ -n "$STEP_KEEPS" ]] && ! only_plugins_added "$STEP_KEEPS"; then note_others_edit "$STEP_FILE"; fi
  find_others_edits "$STEP_FILE"
  STEP_FILE=""; STEP_KEEPS=""; STEP_HASHED=0; STEP_EXPECTS=""
}
writes() {
  local rc
  find_others_edits "$1"
  STEP_FILE="$1"; shift
  if [[ "$1" == install_plugins ]]; then STEP_KEEPS="$(settings_now)"; fi
  "$@"; rc=$?
  end_write
  return "$rc"
}
seeded_critics() { grep -qF "$CLAUDE_ONLY_CRITICS_MARKER" "$TARGET/scripts/cr/critics.local.json" 2>/dev/null; }
track_seeded_critics() {
  seeded_critics && [[ " ${SHARED_FILES[*]} " != *" scripts/cr/critics.local.json "* ]] && SHARED_FILES+=(scripts/cr/critics.local.json)
  return 0
}
shared_file_hashes() {
  local f i written
  track_seeded_critics
  for f in "${SHARED_FILES[@]}"; do
    edited_by_others "$f" && continue
    written=""
    for i in "${!WRITTEN_FILES[@]}"; do
      [[ "${WRITTEN_FILES[i]}" != "$f" ]] || written="${WRITTEN_HASHES[i]:-}"
    done
    if [[ -z "$written" ]]; then
      [[ -f "$TARGET/$f" ]] && file_hash "$f"
    elif [[ "$written" != absent ]]; then
      echo "$written"
    fi
  done
  return 0
}
install_marker() {
  echo "$(git -C "$TARGET" rev-parse --absolute-git-dir)/himmel-install-pending"
}
note_old_ones_as_644() { sed 's/^[0-9a-f]*$/& 100644/' "$(install_marker)"; }
USER_EDITED=""
mark_install_pending() {
  [[ $DRY_RUN -eq 0 && $PRE_EDITED -eq 0 && -e "$TARGET/.git" && ! "$TARGET" -ef "$HIMMEL_ROOT" ]] || return 0
  end_write
  find_others_edits
  shared_file_hashes > "$(install_marker)"
}
snapshot_user_edits() {
  [[ -e "$TARGET/.git" ]] || return 0
  track_seeded_critics
  USER_EDITED="$(git -C "$TARGET" status --porcelain --untracked-files=all -- "${SHARED_FILES[@]}" | cut -c4- | tr '\n' ' ')"
  [[ -n "$USER_EDITED" ]] || return 0
  local marker; marker="$(install_marker)"
  if [[ -f "$marker" && "$(shared_file_hashes)" == "$(note_old_ones_as_644)" ]] \
     && git -C "$TARGET" diff --cached --quiet -- "${SHARED_FILES[@]}"; then
    return 0
  fi
  PRE_EDITED=1
  [[ -f "$marker" ]] || return 0
  local f note users=""
  note="$(note_old_ones_as_644)" || return 1
  for f in $USER_EDITED; do
    grep -qxF -- "$(file_hash "$f")" <<< "$note" || users+="$f "
  done
  USER_EDITED="${users:-$USER_EDITED}"
}

say_left_out() {
  if [[ ${#OTHERS_EDITS[@]} -gt 0 ]]; then
    echo "  left out of the install commit, because they changed while the installer ran: ${OTHERS_EDITS[*]}"
    echo "  Look at them and commit them yourself."
  fi
}

commit_install() {
  [[ -e "$TARGET/.git" ]] || return 0
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  local branch f ans
  branch="$(git -C "$TARGET" symbolic-ref --short -q HEAD || true)"
  case "$branch" in main|master) ;; *) return 0 ;; esac
  if [[ ${#COPY_REFUSED[@]} -gt 0 ]]; then
    echo "  the install is not committed: some files could not be replaced (listed below)."
    return 0
  fi
  if [[ $PRE_EDITED -eq 1 ]]; then
    echo "  these files already had uncommitted edits, so the install is not auto-committed (it would sweep them in): $USER_EDITED"
    echo "  Commit your edits first, then re-run: bash $(printf '%q' "$HIMMEL_ROOT/scripts/adopt.sh") --scope project --target $(printf '%q' "$TARGET") --commit-install"
    return 0
  fi
  local -a paths=() codex=() antigravity=()
  if [[ "$CODEX_STATE" == ready ]]; then
    if git -C "$TARGET" check-ignore -q -- "$CODEX_HOOKS"; then
      for f in "${!PORTABLE_FILES[@]}"; do [[ "${PORTABLE_FILES[f]}" != .codex/* ]] || unset "PORTABLE_FILES[f]"; done
      echo "  Git ignores $CODEX_HOOKS in this project, so the Codex checks stay out of the install commit."
    else
      codex=("$CODEX_HOOKS")
    fi
  fi
  if [[ "$ANTIGRAVITY_STATE" == ready ]]; then
    if git -C "$TARGET" check-ignore -q -- "$ANTIGRAVITY_HOOKS"; then
      echo "  Git ignores $ANTIGRAVITY_HOOKS in this project, so the Antigravity checks stay out of the install commit."
    else
      antigravity=("$ANTIGRAVITY_HOOKS")
    fi
  fi
  local ignored=""
  for f in "${!PORTABLE_FILES[@]}"; do
    case "${PORTABLE_FILES[f]}" in
      .claude/skills/*|.agents/skills/*)
        git -C "$TARGET" check-ignore -q -- "${PORTABLE_FILES[f]}" || continue
        ignored="$ignored ${PORTABLE_FILES[f]}"
        unset "PORTABLE_FILES[f]" ;;
    esac
  done
  [[ -z "$ignored" ]] || echo "  Git ignores these skills in this project, so they stay out of the install commit and out of new worktrees:$ignored"
  if [[ $DRY_RUN -eq 0 ]]; then
    find_others_edits
    for f in "${PORTABLE_FILES[@]}"; do [[ -e "$TARGET/$f" ]] || note_others_edit "$f"; done
  fi
  for f in "${PORTABLE_FILES[@]}" .claude/settings.json .worktreeinclude scripts/ci/ci-trust-paths.txt ${codex[@]+"${codex[@]}"} ${antigravity[@]+"${antigravity[@]}"}; do
    [[ -e "$TARGET/$f" ]] && paths+=("$f")
  done
  for f in ${RETIRED_GONE[@]+"${RETIRED_GONE[@]}"}; do
    if [[ ! -e "$TARGET/$f" ]] && git -C "$TARGET" cat-file -e "HEAD:$f" 2>/dev/null; then paths+=("$f"); fi
  done
  if seeded_critics; then paths+=(scripts/cr/critics.local.json); fi
  if [[ -z "$(git -C "$TARGET" status --porcelain -- "${paths[@]}")" ]]; then
    [[ $COMMIT_INSTALL -ne 1 ]] || say_left_out
    return 0
  fi
  if [[ $COMMIT_INSTALL -ne 1 ]]; then
    if [[ $DRY_RUN -eq 0 && -t 0 && -t 1 ]]; then
      read -r -p "  Commit the install on $branch now (the one allowed commit there)? [y/N] " ans || ans=""
      [[ "$ans" == [yY]* ]] && COMMIT_INSTALL=1
    fi
    if [[ $COMMIT_INSTALL -ne 1 ]]; then
      echo "  The install is uncommitted on $branch, which the git gates now refuse commits on."
      echo "  Commit it once with: bash $(printf '%q' "$HIMMEL_ROOT/scripts/adopt.sh") --scope project --target $(printf '%q' "$TARGET") --commit-install"
      [[ $DRY_RUN -eq 1 ]] || { find_others_edits; shared_file_hashes > "$(install_marker)"; }
      return 0
    fi
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: git -C $TARGET add + commit --no-verify the installed files"
    return 0
  fi
  local gitdir own
  gitdir="$(git -C "$TARGET" rev-parse --absolute-git-dir)" || return 1
  own="$gitdir/adopt-index.$$"
  if ! hold_index_lock "$gitdir/index.lock"; then
    echo "  WARNING: another Git program is working in $TARGET ($gitdir/index.lock exists), so the install is not committed - run this again with --commit-install, or commit it by hand" >&2
    mark_install_pending
    return 0
  fi
  commit_in_own_index "$own" "$branch" "${paths[@]}" \
    || { echo "  WARNING: could not commit the install - commit it by hand" >&2; mark_install_pending; }
  release_index_lock
  rm -f "$own" "$own.lock" "$own.real" "$own.real.lock" "$own.msg" "$own.hook" "$own.hook.lock"
  say_left_out
}

INSTALL_RC=0
INDEX_LOCK=""
hold_index_lock() {
  local try
  for try in 1 2 3 4 5 6 7 8 9 10; do
    if ( set -C; : > "$1" ) 2>/dev/null; then INDEX_LOCK="$1"; return 0; fi
    [[ $try -eq 10 ]] || sleep 0.5
  done
  return 1
}
release_index_lock() {
  [[ -z "$INDEX_LOCK" ]] || rm -f "$INDEX_LOCK"
  INDEX_LOCK=""
}

update_real_index() {
  local real="$1/index" new="$2" f staged
  local -a sync=()
  if [[ -e "$real" ]]; then cp -p "$real" "$new" || return 1; fi
  local -x GIT_INDEX_FILE="$new"
  staged="$(git -C "$TARGET" diff --cached --name-only --no-renames "${base:-$(git -C "$TARGET" hash-object -t tree /dev/null)}" -- "${ours[@]}")" || return 1
  staged=" ${staged//$'\n'/ } "
  for f in "${ours[@]}"; do [[ "$staged" == *" $f "* ]] || sync+=("$f"); done
  [[ ${#sync[@]} -gt 0 ]] || return 0
  git -C "$TARGET" reset -q "$made" -- "${sync[@]}" || return 1
  # prim-ok: the real index, replaced by rename while its own index.lock is held, as git does it
  mv -f "$new" "$real"
}

commit_in_own_index() {
  local -x GIT_INDEX_FILE="$1"
  local branch="$2" msg="chore: add himmel" f i staged mode base made
  shift 2
  for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    if git -C "$TARGET" rev-parse -q --verify "$f" >/dev/null; then echo "  a merge, cherry-pick or revert is going on in $TARGET; finish it first" >&2; return 1; fi
  done
  base="$(git -C "$TARGET" rev-parse -q --verify HEAD)" || base=""
  if [[ -n "$base" ]]; then git -C "$TARGET" read-tree "$base" || return 1; fi
  git -C "$TARGET" add -- "$@" || return 1
  for i in "${!WRITTEN_FILES[@]}"; do
    f="${WRITTEN_FILES[i]}"
    staged="$(staged_hash "$f")"
    [[ "$staged" == "${WRITTEN_HASHES[i]}" ]] || [[ " $* " != *" $f "* ]] || note_others_edit "$f"
  done
  for f in "${PORTABLE_FILES[@]}"; do
    mode=100644
    if [[ " ${EXEC_COPIES[*]-} " == *" $f "* ]] && modes_count; then mode=100755; fi
    [[ "$(staged_hash "$f")" == "$(copy_source "$f" | git -C "$TARGET" hash-object --path "$f" --stdin) $mode" ]] || note_others_edit "$f"
  done
  while IFS= read -r f; do note_others_edit "$f"; done < <(git -C "$TARGET" diff --name-only -- "$@")
  local -a ours=()
  for f in "$@"; do
    if edited_by_others "$f"; then git -C "$TARGET" reset -q -- "$f" || return 1; else ours+=("$f"); fi
  done
  if git -C "$TARGET" diff --cached --quiet; then return 0; fi
  made="$base"
  commit_ours || return 1
  [[ ${#ours[@]} -gt 0 ]] || return 0
  update_real_index "${GIT_INDEX_FILE%/*}" "$GIT_INDEX_FILE.real" || return 1
  rm -f "$(install_marker)"
  echo "  committed the install on $branch ($msg)"
}

say_overtaken() {
  local why="$1"; shift
  echo "  changed while the install was being committed, and $why, so the install commit holds the installer's version of: $*"
  echo "  Your own version is still in the folder; commit it yourself."
}

run_hook() (
  cd "$TARGET" || exit 1
  hook="$(git rev-parse --git-path "hooks/$1")" || exit 1
  shift
  [[ -x "$hook" ]] || exit 0
  cp "$GIT_INDEX_FILE" "$GIT_INDEX_FILE.hook" || exit 1
  GIT_INDEX_FILE="$GIT_INDEX_FILE.hook" "$hook" "$@" </dev/null
)

commit_ours() {
  local new tree base_tree f why moved now message="$GIT_INDEX_FILE.msg"
  local -a late sign=() kept
  base_tree="$(git -C "$TARGET" rev-parse -q --verify "${base:-none}^{tree}")" || base_tree="$(git -C "$TARGET" hash-object -t tree /dev/null)" || return 1
  [[ "$(git -C "$TARGET" config --type=bool commit.gpgsign)" != true ]] || sign=(-S)
  printf '%s\n' "$msg" > "$message" || return 1
  run_hook prepare-commit-msg "$message" message || return 1
  if [[ -z "$(git -C "$TARGET" stripspace < "$message")" ]]; then echo "  the project's prepare-commit-msg hook left the commit message empty, so nothing is committed" >&2; return 1; fi
  while :; do
    late=(); kept=()
    while IFS= read -r f; do late+=("$f"); done < <(git -C "$TARGET" diff --name-only -- "${ours[@]}")
    if [[ ${#late[@]} -eq 0 && "$made" != "$base" ]]; then break; fi
    if [[ ${#late[@]} -gt 0 ]]; then
      if [[ -n "$base" ]]; then git -C "$TARGET" reset -q "$base" -- "${late[@]}"; else git -C "$TARGET" update-index --force-remove -- "${late[@]}"; fi || return 1
    fi
    tree="$(git -C "$TARGET" write-tree)" || return 1
    if [[ "$tree" == "$base_tree" && ( -n "$base" || -z "$made" ) ]]; then
      new="$base"
    else
      new="$(git -C "$TARGET" stripspace < "$message" | git -C "$TARGET" commit-tree ${base:+-p "$base"} ${sign[@]+"${sign[@]}"} -F - "$tree")" || return 1
    fi
    if [[ "$new" != "$made" ]] && ! git -C "$TARGET" update-ref -m "commit: $msg" HEAD "$new" "$made"; then
      why="another commit followed at once"; moved="the branch moved while the install was being committed"
      now="$(git -C "$TARGET" rev-parse -q --verify HEAD)" || now=""
      if [[ "$now" == "$made" ]]; then why="Git refused to update that commit"; moved="Git refused to add the install commit to the branch (its reason stands above)"; fi
      if [[ "$made" != "$base" ]]; then say_overtaken "$why" "${late[@]}"; break; fi
      echo "  $moved, so nothing is committed" >&2
      return 1
    fi
    made="$new"
    for f in ${late[@]+"${late[@]}"}; do note_others_edit "$f"; done
    for f in "${ours[@]}"; do edited_by_others "$f" || kept+=("$f"); done
    ours=(${kept[@]+"${kept[@]}"})
    if [[ "$made" == "$base" ]]; then ours=(); return 0; fi
    [[ ${#ours[@]} -gt 0 ]] || return 0
  done
  run_hook post-commit || true
}

install_plugins() {
  if [[ "${CLAUDE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "──── Skipping plugin install ('claude' not found — non-Claude adopter) ────"
    return 0
  fi
  echo "──── Installing plugins (--scope $SCOPE) ────"
  local args=(--scope "$SCOPE")
  [[ $DRY_RUN -eq 1 ]] && args+=(--dry-run)
  if [[ "$SCOPE" == "project" ]]; then
    args+=(--strip-user-enable)
    [[ "$PROFILE" == core && ! "$TARGET" -ef "$HIMMEL_ROOT" ]] && args+=(--plugin-set starter)
    [[ $WITH_GUARD_PLUGIN -eq 1 ]] && args+=(--also himmel-guard@himmel)
    ( cd "$TARGET" && bash "$HIMMEL_ROOT/scripts/machine-setup/install-plugins.sh" "${args[@]}" )
  else
    bash "$HIMMEL_ROOT/scripts/machine-setup/install-plugins.sh" "${args[@]}"
  fi
}

wire_guard_plugin() {
  local settings="$TARGET/.claude/settings.local.json" updated container_absent=0
  if [[ -L "$TARGET/.claude" || -L "$settings" ]]; then
    echo "  WARNING: himmel-guard: not enabled ($settings is reached through a symlink)" >&2
    return 0
  fi
  if jq -e '.enabledPlugins["himmel-guard@himmel"] == false' "$settings" >/dev/null 2>&1; then
    echo "  himmel-guard: left disabled (turned off in $settings)"
    return 0
  fi
  if [[ "${CLAUDE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "  himmel-guard: not enabled ('claude' not found, so it was not installed)"
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: enable himmel-guard@himmel → $settings"
    return 0
  fi
  mkdir -p "$TARGET/.claude"
  [[ -s "$settings" ]] || printf '{}\n' > "$settings"
  if jq -e '.enabledPlugins["himmel-guard@himmel"] == true' "$settings" >/dev/null 2>&1; then
    echo "  himmel-guard: already enabled in $settings"
    return 0
  fi
  jq -e 'has("enabledPlugins")' "$settings" >/dev/null 2>&1 || container_absent=1
  # shellcheck source=scripts/lib/prim.sh
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/lib/prim.sh"
  if updated=$(jq -e '.enabledPlugins = ((.enabledPlugins // {}) + {"himmel-guard@himmel": true})' "$settings"); then
    atomic_write "$settings" <<< "$updated" || return 1
    echo "  himmel-guard: enabled in $settings"
    prov_record create json-key "$settings" --unit /enabledPlugins/himmel-guard@himmel --scope project \
      --class code --row project-settings --writer adopt.sh --pre-absent --post-json true \
      || echo "  warning: provenance record failed for $settings" >&2
    if [[ $container_absent -eq 1 ]]; then
      prov_record create json-key "$settings" --unit /enabledPlugins --scope project \
        --class code --row project-settings --writer adopt.sh --pre-absent \
        --post-json "$(jq -c .enabledPlugins "$settings")" \
        || echo "  warning: provenance record failed for $settings" >&2
    fi
  else
    echo "  WARNING: himmel-guard was not enabled ($settings is not valid JSON)" >&2
  fi
}

wire_statusline_core() {
  local settings
  if [[ "$SCOPE" == "project" ]]; then
    settings="$TARGET/.claude/settings.local.json"
  else
    settings="$HOME/.claude/settings.json"
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: wire statusLine → $settings (himmel: $HIMMEL_ROOT)"
    return
  fi
  bash "$HIMMEL_ROOT/scripts/lib/wire-statusline.sh" "$settings" "$HIMMEL_ROOT"
}

wire_himmel_repo_core() {
  local settings
  if [[ "$SCOPE" == "project" ]]; then
    echo "  env.HIMMEL_REPO: not written to the shared file at project scope"
    return
  else
    settings="$HOME/.claude/settings.json"
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: wire env.HIMMEL_REPO → $settings (himmel: $HIMMEL_ROOT)"
    return
  fi
  bash "$HIMMEL_ROOT/scripts/lib/wire-himmel-repo.sh" "$settings" "$HIMMEL_ROOT"
}

wire_luna_vault_path() {
  local dest="$1" settings
  if [[ "$SCOPE" == "project" ]]; then
    settings="$TARGET/.claude/settings.local.json"
    echo "  env.LUNA_VAULT_PATH: not written at project scope; station-env copies it from himmel.conf (to record this vault there: himmelctl config set luna.vaultPath $(printf '%q' "$dest"))"
    bash "$HIMMEL_ROOT/scripts/lib/wire-pretooluse-hooks.sh" --sessionend "$settings" "$HIMMEL_ROOT" "$DRY_RUN" \
      || echo "  WARNING: the SessionEnd hook was not wired into $settings; re-run adopt" >&2
    move_sessionend_to_local || echo "  WARNING: the SessionEnd hook was not moved to the local file; re-run adopt" >&2
    return
  fi
  settings="$HOME/.claude/settings.json"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: wire env.LUNA_VAULT_PATH and the SessionEnd hook → $settings (vault: $dest)"
    return
  fi
  bash "$HIMMEL_ROOT/scripts/lib/wire-luna-vault.sh" "$settings" "$dest"
}

wire_handover_dir_luna() {
  local dest="$1" hdir settings envfile existing conf
  if [[ "$HANDOVER_MODE" == "inline" ]]; then
    echo "  handover.mode=inline — leaving env.HANDOVER_DIR unset"
    return
  fi
  hdir="$dest/handovers"
  if [[ "$SCOPE" == "project" ]]; then
    echo "  env.HANDOVER_DIR: not written at project scope (station-env copies it from himmel.conf)"
    return
  fi
  settings="$HOME/.claude/settings.json"
  if [[ -f "$settings" ]] && command -v jq >/dev/null 2>&1; then
    existing="$(jq -r '.env.HANDOVER_DIR // empty' "$settings" 2>/dev/null || true)"
    if [[ -n "$existing" ]]; then
      echo "  env.HANDOVER_DIR already set in $settings ($existing) — leaving it (re-adopt reproduces, never resets)"
      prov_record noop json-key "$settings" --unit /env/HANDOVER_DIR --scope "$SCOPE" --class code \
        --row "$SCOPE-settings" --writer adopt.sh --field preexisted=true \
        --pre-json "$(jq -nc --arg v "$existing" '$v')" --post-json "$(jq -nc --arg v "$existing" '$v')" \
        || echo "  warning: provenance record failed for env.HANDOVER_DIR (left as it was)" >&2
      return
    fi
  fi
  for conf in "$HOME/.himmel/himmel.conf.local" "$HOME/.himmel/himmel.conf"; do
    if [[ -f "$conf" ]] && grep -qE '^[[:space:]]*HANDOVER_DIR=[[:space:]]*(["'"'"'][^"'"'"']|[^[:space:]"'"'"'])' "$conf"; then
      echo "  HANDOVER_DIR already set in $conf — leaving it, not wiring env.HANDOVER_DIR into $settings"
      return
    fi
  done
  envfile="$HIMMEL_ROOT/.env"
  if [[ -f "$envfile" ]] && grep -qE '^[[:space:]]*HANDOVER_DIR=' "$envfile"; then
    echo "  HANDOVER_DIR already set in $envfile (via /handover-setup) — leaving it, not wiring env.HANDOVER_DIR into $settings"
    return
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: mkdir -p $hdir"
    echo "DRY: wire env.HANDOVER_DIR → $settings (handover dir: $hdir)"
    return
  fi
  mkdir -p "$hdir"
  # shellcheck disable=SC1003  # '\\' is a literal backslash for tr, not a quote escape
  hdir="$(cd "$hdir" && pwd | tr '\\' '/')"
  bash "$HIMMEL_ROOT/scripts/lib/wire-handover-dir.sh" "$settings" "$hdir"
}

fill_env_core() {
  [[ $DRY_RUN -eq 1 ]] && { echo "DRY: fill $HIMMEL_ROOT/.env"; return; }
  if [[ ! -f "$HIMMEL_ROOT/.env" ]] && [[ -f "$HIMMEL_ROOT/.env.example" ]]; then
    cp "$HIMMEL_ROOT/.env.example" "$HIMMEL_ROOT/.env"
  fi
  if [[ -f "$HIMMEL_ROOT/.env" ]]; then
    bash "$HIMMEL_ROOT/scripts/setup/fill-env.sh" "$HIMMEL_ROOT/.env" "$HIMMEL_ROOT/.env.example" \
      || echo "  WARNING: fill-env failed; continuing." >&2
  fi
}

verify_qmd_reranker() {
  case "$(printf '%s' "${QMD_RERANK:-}" | tr '[:upper:]' '[:lower:]')" in
    off|0|false)
      echo "  WARNING: QMD_RERANK=${QMD_RERANK} turns qmd's reranker off for every search — unset it so searches rerank." >&2
      return 0 ;;
  esac
  local cfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml"
  local models="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/models"
  case "$(printf '%s' "${QMD_RERANK_MODEL:-}" | tr '[:upper:]' '[:lower:]')" in
    openai:*) echo "  qmd rerank: remote reranker configured (QMD_RERANK_MODEL)."; return 0 ;;
  esac
  if grep -Eqis "^[[:space:]]*rerank:[[:space:]]*[\"']?openai:" "$cfg" 2>/dev/null; then
    echo "  qmd rerank: remote reranker configured ($cfg)."
    return 0
  fi
  if compgen -G "$models/*reranker*.gguf" >/dev/null 2>&1; then
    echo "  qmd rerank: local reranker model present (pass rerank:true on the MCP query tool; see the qmd skill)."
  else
    echo "  WARNING: no local reranker model under $models — qmd searches will be unreranked." >&2
    echo "  Pull it: qmd pull" >&2
  fi
  return 0
}

wire_qmd_boot_unit() {
  local off="${QMD_DAEMON_OFF_FLAG:-$HOME/.himmel/state/qmd-daemon.off}"  # t13b-ok: names the qmd off flag only, starts nothing
  local ensure="$HIMMEL_ROOT/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh"  # t13b-ok: names the install script only, starts nothing
  if [[ "${QMD_DAEMON_DISABLED:-}" == "1" || -e "$off" ]]; then  # t13b-ok: reads the qmd off switch only, starts nothing
    echo "  qmd boot unit: skipped (qmd is switched off by the operator)"
    return 0
  fi
  [[ "$(uname -s 2>/dev/null)" == "Linux" ]] || return 0
  command -v "${QMD_SYSTEMCTL:-systemctl}" >/dev/null 2>&1 || {
    echo "  qmd boot unit: skipped (no systemctl on PATH)"
    return 0
  }
  [[ -f "$ensure" ]] || return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    printf 'DRY: bash %q --install-boot-unit\n' "$ensure"
    return 0
  fi
  bash "$ensure" --install-boot-unit \
    || printf '  WARNING: qmd boot unit install failed — continuing. Retry: bash %q --install-boot-unit\n' "$ensure" >&2
}

start_qmd_server() {
  local ensure="$HIMMEL_ROOT/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh"
  [[ -f "$ensure" ]] || return 0
  bash "$ensure" \
    || printf '  WARNING: the qmd server did not start — the next Claude session tries again. By hand: bash %q\n' "$ensure" >&2
}

wire_qmd_core() {
  if [[ "${BUN_AVAILABLE:-1}" -eq 0 ]]; then
    echo "──── Skipping qmd wiring (bun not found) ────"
    echo "  Install bun to enable qmd search: https://bun.sh"
    return 0
  fi
  echo "──── Wiring qmd search ────"
  echo "  Setting up local search downloads about 3 GB (qmd ~1 GB, small local models ~2.1 GB)."
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: bash $HIMMEL_ROOT/scripts/lib/fix-qmd-stub.sh"
  else
    bash "$HIMMEL_ROOT/scripts/lib/fix-qmd-stub.sh" \
      || echo "  WARNING: fix-qmd-stub failed — continuing." >&2
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    qmd_fork_served || echo "DRY: qmd_install"
  elif qmd_install; then
    QMD_READY=1
  else
    echo "  WARNING: qmd install failed — continuing without qmd." >&2
  fi
  if [[ $DRY_RUN -eq 0 && -x "$HOME/.local/bin/qmd" && ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
    printf "  To use qmd in other shells, add this to your shell profile: export PATH=%q:\"\$PATH\"\n" "$HOME/.local/bin"
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: qmd pull (downloads ~2.1 GB of embedding/rerank models)"
  elif has_qmd; then
    echo "  Pulling qmd models (downloads ~2.1 GB of embedding/rerank models)..."
    if ! qmd_cmd pull; then
      echo "  WARNING: qmd pull failed — semantic search needs the models." >&2
      echo "  Pull manually: qmd pull" >&2
    fi
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: verify the qmd reranker (local reranker model present, QMD_RERANK not off)"
  elif has_qmd; then
    verify_qmd_reranker
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: qmd_register_collection $HIMMEL_ROOT himmel"
  elif has_qmd; then
    qmd_register_collection "$HIMMEL_ROOT" himmel || true
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    wire_qmd_boot_unit
  elif has_qmd; then
    wire_qmd_boot_unit
    start_qmd_server
  fi
}

build_jira_cli() {
  local jira_dir="$HIMMEL_ROOT/scripts/jira"
  if [[ -d "$jira_dir/node_modules" && -f "$jira_dir/dist/index.js" ]]; then
    echo "  jira CLI dist already built — skipping"
    return 0
  fi
  local pm="" get=install
  if command -v npm >/dev/null 2>&1; then
    pm=npm get=ci
  elif command -v bun >/dev/null 2>&1; then
    pm=bun
  fi
  if [[ -z "$pm" ]]; then
    echo "  jira CLI: skipping build (no npm or bun — install one to build dist/)." >&2
    echo "  Manual: (cd scripts/jira && npm ci && npm run build)" >&2
    return 0
  fi
  echo "──── Building jira CLI (scripts/jira/dist) ────"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: (cd scripts/jira && $pm $get && $pm run build)"
    return 0
  fi
  local ok=1
  if [[ "$pm" == "npm" ]]; then
    ( cd "$jira_dir" && npm ci --silent && npm run build --silent ) || ok=0
  else
    ( cd "$jira_dir" && bun install && bun run build ) || ok=0
  fi
  if [[ $ok -eq 1 ]]; then
    ( HIMMEL_UPDATE_LIB=1 . "$HIMMEL_ROOT/scripts/himmel-update.sh" && _rs_stamp_built jira_cli "$(_rs_source_stamp jira_cli)" ) \
      || echo "  WARNING: could not note what the jira CLI was built from; the page Health will ask for a rebuild." >&2
    echo "  jira CLI built. Invoke: node $HIMMEL_ROOT/scripts/jira/dist/index.js --help"
  else
    echo "  WARNING: jira CLI build failed — continuing (the preflight flagged this too)." >&2
    echo "  Manual: (cd scripts/jira && $pm $get && $pm run build)" >&2
  fi
}

note_unrefreshed_opt_ins() {
  local qmd_dir="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}"
  if [[ $WITH_QMD -eq 0 ]] && grep -Eqs '^ +himmel:[[:space:]]*$' "$qmd_dir/index.yml" "$qmd_dir/index.yaml"; then
    echo "  NOTE: an existing qmd himmel collection is left as it is; add --with-qmd to re-run the qmd step."
  fi
  if [[ $WITH_JIRA -eq 0 && -f "$HIMMEL_ROOT/scripts/jira/dist/index.js" ]]; then
    echo "  NOTE: an existing jira CLI build is left as it is; add --with-jira to re-run the jira step."
  fi
}

_native_hook_rec() {
  local op="$1" kind="$2" path="$3" row="$4"
  shift 4
  prov_record "$op" "$kind" "$path" --scope project --class code --row "$row" --writer adopt.sh "$@" \
    || echo "  warning: provenance record failed for $path (uninstall still handles it from the manifest)" >&2
  return 0
}

install_precommit_pack_payload() {
  local payload_dir="$1" packs_src="$HIMMEL_ROOT/scripts/precommit-packs" packs_dst gl commit
  packs_dst="$payload_dir/packs"
  [[ ! -L "$payload_dir" && ! -L "$packs_dst" ]] || return 1
  mkdir -p "$packs_dst" || return 1
  local f
  for f in run.sh canon.sh gitleaks-default.toml VERSION; do
    if ! cp "$packs_src/$f" "$packs_dst/$f.new" || ! mv -f "$packs_dst/$f.new" "$packs_dst/$f"; then
      rm -f "$packs_dst/$f.new"
      return 1
    fi
  done
  chmod +x "$packs_dst/run.sh" || return 1
  mkdir -p "$payload_dir/scripts/guardrails" "$payload_dir/scripts/lib" || return 1
  cp "$HIMMEL_ROOT/scripts/guardrails/leak-classes.sh" "$payload_dir/scripts/guardrails/" || return 1
  cp "$HIMMEL_ROOT/scripts/lib/staged-net-diff.sh" "$HIMMEL_ROOT/scripts/lib/project-mode.sh" "$HIMMEL_ROOT/scripts/lib/load-dotenv.sh" "$payload_dir/scripts/lib/" || return 1
  if gl="$(command -v gitleaks 2>/dev/null)" && [[ "$gl" == /* ]]; then
    printf '%s\n' "$(dirname "$gl")" > "$packs_dst/gitleaks.path" || return 1
  else
    echo "  Native commits require gitleaks. Install it before committing." >&2
  fi
  commit="$(git -C "$HIMMEL_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
  printf 'packs=%s\nsource=%s\n' "$(tr -d ' \r\n' < "$packs_src/VERSION")" "$commit" > "$payload_dir/VERSION" || return 1
}

install_native_hooks() {
  local hooks_dir hook script hooks_dir_canon target_canon backup marker
  local common_dir common_dir_canon payload_dir payload_file packs_dir hooks_path_configured
  local payload_pre packs_pre hop hsnap prior_marker
  local -a hpre
  marker='# native invariant gate; lint hooks require pre-commit.'
  prior_marker='-2771: native invariant gate; lint hooks require pre-commit.'
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: place executable native commit-msg, pre-commit, pre-push hooks in $TARGET (used when the target has no .pre-commit-config.yaml, or pre-commit is unavailable or fails)"
    echo "DRY: copy native gate scripts, the core pack (requires gitleaks) and guardrails/lib.sh into $TARGET if needed"
    return 0
  fi
  if ! hooks_dir=$(git -C "$TARGET" rev-parse --git-path hooks); then
    echo "  git gate hooks — FAILED (native: cannot resolve hooks directory in $TARGET)" >&2
    return 1
  fi
  [[ "$hooks_dir" == /* ]] || hooks_dir="$TARGET/$hooks_dir"
  hooks_dir_canon="$(_native_hooks_canon "$hooks_dir")"
  target_canon="$(_native_hooks_canon "$TARGET")"
  common_dir="$(git -C "$TARGET" rev-parse --git-common-dir)"
  [[ "$common_dir" == /* ]] || common_dir="$TARGET/$common_dir"
  common_dir_canon="$(_native_hooks_canon "$common_dir")"
  if git -C "$TARGET" config --get core.hooksPath >/dev/null 2>&1; then
    hooks_path_configured=1
    case "$hooks_dir_canon/" in
      "$target_canon"/*) ;;
      *)
        echo "  git gate hooks — FAILED (native: core.hooksPath $hooks_dir_canon is outside $target_canon — unset it or set it to a path inside the target, then re-run)" >&2
        return 1
        ;;
    esac
  else
    hooks_path_configured=0
    case "$hooks_dir_canon/" in
      "$target_canon"/*|"$common_dir_canon"/*) ;;
      *)
        echo "  git gate hooks — FAILED (native: cannot resolve a safe hooks directory for $TARGET — default hooks dir $hooks_dir_canon is outside both the target ($target_canon) and its git common directory ($common_dir_canon); this is not a normal repository layout)" >&2
        return 1
        ;;
    esac
  fi
  if ! mkdir -p "$hooks_dir"; then
    echo "  git gate hooks — FAILED (native: cannot create hooks directory $hooks_dir)" >&2
    return 1
  fi
  if [[ $hooks_path_configured -eq 1 ]]; then
    payload_dir=""
    packs_dir="$common_dir_canon/himmel-payload"
  else
    payload_dir="$hooks_dir/himmel-payload"
    packs_dir="$payload_dir"
  fi
  if [[ -n "$payload_dir" ]]; then
    payload_pre=absent; [[ -e "$payload_dir" ]] && payload_pre=present
    for payload_file in scripts/hooks/check-commit-msg.sh scripts/hooks/check-worktree-isolation.sh scripts/hooks/check-push-target.sh scripts/hooks/check-no-force-push.sh scripts/guardrails/lib.sh scripts/lib/project-mode.sh scripts/lib/load-dotenv.sh scripts/lib/git-clean.sh; do
      if ! mkdir -p "$payload_dir/$(dirname "$payload_file")" || ! cp "$HIMMEL_ROOT/$payload_file" "$payload_dir/$payload_file"; then
        echo "  git gate hooks — FAILED (native: cannot copy $payload_file into $payload_dir)" >&2
        return 1
      fi
    done
    if ! chmod +x "$payload_dir/scripts/hooks/check-commit-msg.sh" \
                  "$payload_dir/scripts/hooks/check-worktree-isolation.sh" \
                  "$payload_dir/scripts/hooks/check-push-target.sh" \
                  "$payload_dir/scripts/hooks/check-no-force-push.sh"; then
      echo "  git gate hooks — FAILED (native: cannot chmod +x payload scripts in $payload_dir)" >&2
      return 1
    fi
    echo "  git gate hooks — payload copied to $payload_dir (shared hooks directory serves other checkouts too; dispatchers fall back to it when their own \$root lacks scripts/hooks)"
  fi
  packs_pre=absent; [[ -e "$packs_dir/packs" ]] && packs_pre=present
  if ! install_precommit_pack_payload "$packs_dir"; then
    echo "  git gate hooks — FAILED (native: cannot stage the pre-commit packs into $packs_dir/packs)" >&2
    return 1
  fi
  if [[ -z "$payload_dir" ]]; then
    payload_pre="$packs_pre"
    echo "  git gate hooks — core.hooksPath is set: packs staged in the git directory ($packs_dir), not in the tracked hooks directory"
  fi
  if [[ $payload_pre == absent ]]; then hpre=(--pre-absent); hop=create; else hpre=(--pre-text present); hop=replace; fi
  local sums
  sums="$(cd "$packs_dir" && find . -type f -print0 | while IFS= read -r -d '' file; do
      digest=$(prov_sha_file "$file") || exit 1
      printf '%s  %s\n' "$digest" "$file"
    done | LC_ALL=C sort)" || return 1
  _native_hook_rec "$hop" tree "$packs_dir" git-hooks "${hpre[@]}" --field payload_checksums=true --post-text "$sums"
  if [[ $hooks_path_configured -eq 1 && ! "$TARGET" -ef "$HIMMEL_ROOT" ]]; then
    for script in scripts/precommit-packs/run.sh scripts/precommit-packs/canon.sh scripts/precommit-packs/gitleaks-default.toml scripts/guardrails/leak-classes.sh scripts/lib/staged-net-diff.sh; do
      if ! copy_recorded "$script"; then
        echo "  git gate hooks — FAILED (native: cannot copy $script into $TARGET)" >&2
        return 1
      fi
    done
    echo "  git gate hooks — core pack copied to $TARGET/scripts too; commit it with your hooks so other clones can run them"
  fi
  if [[ ( "$SCOPE" == "user" || $hooks_path_configured -eq 1 ) && ! "$TARGET" -ef "$HIMMEL_ROOT" ]]; then
    for script in scripts/hooks/check-commit-msg.sh scripts/hooks/check-worktree-isolation.sh scripts/hooks/check-push-target.sh scripts/hooks/check-no-force-push.sh scripts/guardrails/lib.sh scripts/lib/project-mode.sh scripts/lib/load-dotenv.sh scripts/lib/git-clean.sh; do
      if ! copy_recorded "$script"; then
        echo "  git gate hooks — FAILED (native: cannot copy $script into $TARGET)" >&2
        return 1
      fi
    done
  fi
  for hook in commit-msg pre-commit pre-push; do
    case "$hook" in
      commit-msg) script=check-commit-msg.sh ;;
      pre-commit) script=check-worktree-isolation.sh ;;
      pre-push) script=check-push-target.sh ;;
    esac
    hop=create; hpre=(--pre-absent); hsnap=""
    if [[ -L "$hooks_dir/$hook" ]]; then
      backup="$hooks_dir/$hook.himmel-backup"
      if [[ -e "$backup" || -L "$backup" ]]; then
        echo "  git gate hooks — FAILED (native: $backup already exists — move it aside and re-run)" >&2
        return 1
      fi
      if ! mv "$hooks_dir/$hook" "$backup"; then
        echo "  git gate hooks — FAILED (native: cannot back up existing $hooks_dir/$hook)" >&2
        return 1
      fi
      hop=replace; hpre=(--pre-text "symlink:$(readlink "$backup")")
      _native_hook_rec create symlink "$backup" git-hook-backups --pre-absent --post-text "$(readlink "$backup")"
      echo "  git gate hooks — existing $hook (a symlink) backed up to $hook.himmel-backup (chained after the himmel gate only if the link still resolves to something executable; a dangling link will not run)"
    elif [[ -e "$hooks_dir/$hook" ]] && ! grep -qF -e "$marker" -e "$prior_marker" "$hooks_dir/$hook" 2>/dev/null; then
      backup="$hooks_dir/$hook.himmel-backup"
      if [[ -e "$backup" || -L "$backup" ]]; then
        echo "  git gate hooks — FAILED (native: $backup already exists — move it aside and re-run)" >&2
        return 1
      fi
      if ! mv "$hooks_dir/$hook" "$backup"; then
        echo "  git gate hooks — FAILED (native: cannot back up existing $hooks_dir/$hook)" >&2
        return 1
      fi
      hop=replace; hpre=(--pre-file "$backup")
      _native_hook_rec create file "$backup" git-hook-backups --pre-absent --post-file "$backup"
      echo "  git gate hooks — existing $hook backed up to $hook.himmel-backup (still runs: chained after the himmel gate)"
    elif [[ -f "$hooks_dir/$hook" ]] && hsnap="$(mktemp "${TMPDIR:-/tmp}/himmel-hook-pre.XXXXXX")" && cp -p "$hooks_dir/$hook" "$hsnap"; then
      hop=replace; hpre=(--pre-file "$hsnap")
    fi
    if [[ "$hook" == pre-push ]]; then
      if ! cat > "$hooks_dir/$hook" <<HOOK
#!/usr/bin/env bash
$marker
root=\$(git rev-parse --show-toplevel) || exit 1
hook_dir=\${0%/*}
[ "\$hook_dir" != "\$0" ] || hook_dir=.
gate="\$root/scripts/hooks/$script"
[ -f "\$gate" ] || gate="\$hook_dir/himmel-payload/scripts/hooks/$script"
if [ ! -f "\$gate" ]; then
  echo "himmel gate: $script not found in \$root/scripts/hooks or \$hook_dir/himmel-payload — re-run adopt.sh against this repository" >&2
  exit 1
fi
reffile=\$(mktemp "\${TMPDIR:-/tmp}/himmel-prepush.XXXXXX") || exit 1
trap 'rm -f "\$reffile"' EXIT
if [ -t 0 ]; then
  : > "\$reffile"
else
  if ! cat > "\$reffile"; then
    echo "himmel gate: failed to capture the pushed ref list on stdin — refusing to validate a possibly truncated list" >&2
    exit 1
  fi
fi
bash "\$gate" "\$@" < "\$reffile"
gate_rc=\$?
fp_gate="\$root/scripts/hooks/check-no-force-push.sh"
[ -f "\$fp_gate" ] || fp_gate="\$hook_dir/himmel-payload/scripts/hooks/check-no-force-push.sh"
if [ ! -f "\$fp_gate" ]; then
  echo "himmel gate: check-no-force-push.sh not found in \$root/scripts/hooks or \$hook_dir/himmel-payload — re-run adopt.sh against this repository" >&2
  gate_rc=1
else
  bash "\$fp_gate" "\$@" < "\$reffile" || gate_rc=1
fi
pack="\$hook_dir/himmel-payload/packs/run.sh"
[ -f "\$pack" ] || pack="\$(CDPATH='' cd "\$(git rev-parse --git-common-dir)" && pwd)/himmel-payload/packs/run.sh"
[ -f "\$pack" ] || pack="\$root/scripts/precommit-packs/run.sh"
if [ ! -f "\$pack" ]; then
  echo "himmel gate: packs/run.sh not found in \$hook_dir/himmel-payload, the git directory or \$root/scripts/precommit-packs — re-run adopt.sh against this repository" >&2
  gate_rc=1
else
  bash "\$pack" --stage $hook -- "\$@" < "\$reffile" || gate_rc=1
fi
backup="\$hook_dir/$hook.himmel-backup"
backup_rc=0
if [ -x "\$backup" ]; then
  "\$backup" "\$@" < "\$reffile"
  backup_rc=\$?
fi
[ "\$gate_rc" -eq 0 ] && [ "\$backup_rc" -eq 0 ]
HOOK
      then
        echo "  git gate hooks — FAILED (native: cannot write $hooks_dir/$hook)" >&2
        return 1
      fi
    else
      if ! cat > "$hooks_dir/$hook" <<HOOK
#!/usr/bin/env bash
$marker
root=\$(git rev-parse --show-toplevel) || exit 1
hook_dir=\${0%/*}
[ "\$hook_dir" != "\$0" ] || hook_dir=.
gate="\$root/scripts/hooks/$script"
[ -f "\$gate" ] || gate="\$hook_dir/himmel-payload/scripts/hooks/$script"
if [ ! -f "\$gate" ]; then
  echo "himmel gate: $script not found in \$root/scripts/hooks or \$hook_dir/himmel-payload — re-run adopt.sh against this repository" >&2
  exit 1
fi
bash "\$gate" "\$@"
gate_rc=\$?
pack="\$hook_dir/himmel-payload/packs/run.sh"
[ -f "\$pack" ] || pack="\$(CDPATH='' cd "\$(git rev-parse --git-common-dir)" && pwd)/himmel-payload/packs/run.sh"
[ -f "\$pack" ] || pack="\$root/scripts/precommit-packs/run.sh"
if [ ! -f "\$pack" ]; then
  echo "himmel gate: packs/run.sh not found in \$hook_dir/himmel-payload, the git directory or \$root/scripts/precommit-packs — re-run adopt.sh against this repository" >&2
  gate_rc=1
else
  bash "\$pack" --stage $hook -- "\$@" || gate_rc=1
fi
backup="\$hook_dir/$hook.himmel-backup"
backup_rc=0
if [ -x "\$backup" ]; then
  "\$backup" "\$@"
  backup_rc=\$?
fi
[ "\$gate_rc" -eq 0 ] && [ "\$backup_rc" -eq 0 ]
HOOK
      then
        echo "  git gate hooks — FAILED (native: cannot write $hooks_dir/$hook)" >&2
        return 1
      fi
    fi
    if ! chmod +x "$hooks_dir/$hook"; then
      echo "  git gate hooks — FAILED (native: cannot make $hooks_dir/$hook executable)" >&2
      return 1
    fi
    _native_hook_rec "$hop" file "$hooks_dir/$hook" git-hooks "${hpre[@]}" --post-file "$hooks_dir/$hook"
    [[ -z "$hsnap" ]] || rm -f "$hsnap"
  done
  echo "  git gate hooks — placed (native, no pre-commit framework: lint hooks absent)"
}

install_precommit_hooks() {
  if [[ $SKIP_HOOKS -eq 1 ]]; then
    echo "  git hooks: skipped (--skip-hooks)"
    return 0
  fi
  if [[ ! -e "$TARGET/.git" ]]; then
    echo "  git hooks: skipping ($TARGET is not a git repo)"
    return 0
  fi
  if [[ ! -f "$TARGET/.pre-commit-config.yaml" ]]; then
    echo "──── Installing git gate hooks ($TARGET) ────"
    echo "  no .pre-commit-config.yaml in $TARGET — placing the native gates (the pre-commit framework would skip every run without one)"
    install_native_hooks
    return $?
  fi
  local precommit_bin="pre-commit"
  if ! command -v pre-commit >/dev/null 2>&1; then
    local installer install_output candidate
    precommit_bin=""
    for installer in uv pipx python3; do
      command -v "$installer" >/dev/null 2>&1 || continue
      case "$installer" in
        uv)
          if ! run uv tool install pre-commit --quiet; then
            echo "  WARNING: git hooks: 'uv tool install pre-commit' failed — trying remaining installers." >&2
          fi
          ;;
        pipx)
          if ! run pipx install pre-commit; then
            echo "  WARNING: git hooks: 'pipx install pre-commit' failed — trying remaining installers." >&2
          fi
          ;;
        python3)
          if [[ $DRY_RUN -eq 1 ]]; then
            echo "DRY: python3 -m pip install --user pre-commit"
          elif ! install_output=$(python3 -m pip install --user pre-commit 2>&1); then
            if grep -q 'externally-managed-environment' <<< "$install_output"; then
              echo "  WARNING: git hooks: pip refused (externally-managed-environment / PEP 668) — falling back to native gates." >&2
            else
              echo "  WARNING: git hooks: 'python3 -m pip install --user pre-commit' failed — falling back to native gates: $install_output" >&2
            fi
          fi
          ;;
      esac
      precommit_bin="$(command -v pre-commit || true)"
      if [[ -z "$precommit_bin" ]]; then
        for candidate in \
          "${UV_TOOL_BIN_DIR:-$HOME/.local/bin}/pre-commit" \
          "${PIPX_BIN_DIR:-$HOME/.local/bin}/pre-commit" \
          "$HOME/.local/bin/pre-commit" \
          "$HOME/.local/pipx/venvs/pre-commit/bin/pre-commit"; do
          if [[ -x "$candidate" ]]; then
            precommit_bin="$candidate"
            break
          fi
        done
      fi
      [[ -z "$precommit_bin" ]] || break
    done
    if [[ $DRY_RUN -eq 1 ]]; then
      install_native_hooks
      precommit_bin="${precommit_bin:-pre-commit}"
    elif [[ -z "$precommit_bin" ]]; then
      echo "  WARNING: git hooks: pre-commit is unavailable after bootstrap — falling back to native gates." >&2
      install_native_hooks
      return $?
    fi
  fi
  echo "──── Installing git gate hooks ($TARGET) ────"
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: (cd $TARGET && $precommit_bin install --allow-missing-config --hook-type pre-commit --hook-type commit-msg --hook-type pre-push)"
    return 0
  fi
  if ( cd "$TARGET" && "$precommit_bin" install --allow-missing-config --hook-type pre-commit --hook-type commit-msg --hook-type pre-push ); then
    echo "  git hooks installed (pre-commit, commit-msg, pre-push)."
  else
    echo "  WARNING: git hook install failed — falling back to native gates." >&2
    install_native_hooks
  fi
}

print_machine_footprint() {
  local claude_cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  local himmel_dir="${HIMMEL_PROVENANCE_DIR:-$HOME/.himmel}"
  echo "──── Machine-level footprint (shared tooling, not scoped by --scope) ────"
  echo "  himmel state dir (~350 KB + backups):  $himmel_dir -- install ledger, backups of files this adopt overwrites, uninstall bundle"
  if [[ $WITH_QMD -eq 1 ]]; then
    if command -v bun >/dev/null 2>&1; then
      echo "  qmd-fork clone (bun present, ~1 GB):   ${QMD_FORK_DIR:-$HOME/.himmel/qmd-fork}"
      echo "  qmd collection registry (bun present): ${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml -- adds a himmel collection machine-wide"
    fi
    echo "  qmd models + search index (~2.1 GB):   ${XDG_CACHE_HOME:-$HOME/.cache}/qmd"
    echo "  bun runtime + global installs:         ${BUN_INSTALL:-$HOME/.bun}"
  fi
  echo "  claude-hud status-line config:         $claude_cfg/claude-hud.json -- config written; himmel-owned legacy plugins/claude-hud/config.json removed after migration"
  echo "  claude-hud regenerable cache:          $claude_cfg/plugins/claude-hud/ -- purged when wiring changes, except config.json, config.undo.json and the daily-cost.json history (also under data/)"
  echo "  workspace-trust entry (himmelctl only): ${WORKSPACE_TRUST_CONFIG:-$HOME/.claude.json} -- the himmelctl wizard writes it; this bare adopt.sh does not"
  echo "  plugin content cache + install ledger: $claude_cfg/plugins/cache/<marketplace>/…, $claude_cfg/plugins/installed_plugins.json"
  echo "  marketplace clones + global registry:  $claude_cfg/plugins/marketplaces/<name>/, $claude_cfg/plugins/known_marketplaces.json -- a --scope project marketplace add still writes both machine-wide"
  echo "  these are shared machine tooling, same as any package manager cache -- --scope project only keeps THIS repo's own settings.json project-local."
}

write_standalone_bundle_core() {
  if [[ "${NODE_AVAILABLE:-1}" -eq 0 ]]; then
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: standalone uninstall bundle (from $HIMMEL_ROOT)"
    return 0
  fi
  # shellcheck disable=SC2016 # single-quoted on purpose: values pass via process.argv, not shell expansion
  node -e '
const path = require("path");
const bundleLib = require(process.argv[1]);
const { nodeScriptCmd } = require(process.argv[2]);
const repoRoot = process.argv[3];
const targetDir = path.resolve(process.argv[4]);
bundleLib.writeStandaloneBundle(repoRoot);
const bundleDir = bundleLib.bundleDir();
let bundleOk = false;
try {
  const meta = JSON.parse(require("fs").readFileSync(path.join(bundleDir, "bundle.json"), "utf8"));
  bundleOk = meta && meta.marker === bundleLib.BUNDLE_MARKER;
} catch (_e) { /* no bundle, or not ours */ }
if (bundleOk) {
  console.log(`To uninstall later, run from the adopted project directory (${targetDir}): ${nodeScriptCmd(path.join(repoRoot, "scripts", "himmelctl", "bin.js"))} uninstall (if you delete ${repoRoot} first, the fallback still works: ${nodeScriptCmd(path.join(bundleDir, "standalone.js"))} uninstall)`);
}
' "$HIMMEL_ROOT/scripts/himmelctl/lib/standalone-bundle.js" "$HIMMEL_ROOT/scripts/himmelctl/lib/helpers.js" "$HIMMEL_ROOT" "$TARGET"
}

move_sessionend_to_local() {
  local shared="$TARGET/.claude/settings.json" local_f="$TARGET/.claude/settings.local.json"
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: move the SessionEnd hook from $shared to $local_f"
    return 0
  fi
  [[ -s "$shared" ]] || return 0
  jq -e '[(.hooks.SessionEnd // [])[]?.hooks[]?.command // empty | select(test("scripts/hooks/end-session-wiki[.]sh"))] | length > 0' "$shared" >/dev/null 2>&1 || return 0
  bash "$HIMMEL_ROOT/scripts/lib/wire-pretooluse-hooks.sh" --sessionend "$local_f" "$HIMMEL_ROOT" 0 || return 1
  rewrites_settings bash "$HIMMEL_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --sessionend "$shared" 0
}

strip_shared_station_items() {
  local shared="$TARGET/.claude/settings.json" local_f="$TARGET/.claude/settings.local.json" before new
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: strip the statusLine, HUD key, clone-path hooks and himmel marketplace entry from $shared"
    return 0
  fi
  [[ -s "$shared" ]] || return 0
  if ! jq -e 'type == "object"' "$shared" >/dev/null 2>&1; then
    echo "  WARNING: $shared is not a JSON object -- leaving it as it is" >&2
    return 0
  fi
  rewrites_settings bash "$HIMMEL_ROOT/scripts/lib/unwire-statusline.sh" "$shared" || return 1
  rewrites_settings bash "$HIMMEL_ROOT/scripts/lib/unwire-pretooluse-hooks.sh" --sessionstart "$shared" 0 || return 1
  local moved=0
  move_sessionend_to_local || moved=1
  before="$(file_hash .claude/settings.json)"
  # shellcheck disable=SC2016  # $loc is a jq variable
  if ! new="$(jq --slurpfile loc <(cat "$local_f" 2>/dev/null || echo '{}') '
      (if (.env | type) == "object" then del(.env.CLAUDE_HUD_ALLOW_EXTRA_CMD) | if (.env | length) == 0 then del(.env) else . end else . end)
      | if (($loc[0].extraKnownMarketplaces.himmel // null) != null)
           and ((.extraKnownMarketplaces | type) == "object")
           and (.extraKnownMarketplaces.himmel.source.source? == "directory")
        then del(.extraKnownMarketplaces.himmel)
             | if (.extraKnownMarketplaces | length) == 0 then del(.extraKnownMarketplaces) else . end
        else . end
    ' "$shared")" || [[ -z "$new" ]]; then
    echo "  WARNING: could not strip the HUD key / marketplace entry from $shared" >&2
    return 1
  fi
  find_others_edits .claude/settings.json
  replace_settings "$before" <<< "$new" || return 1
  [[ $moved -eq 0 ]] || return 1
  echo "  shared settings: station items stripped (replacements are in $local_f)"
}

strip_mcp_json_graphify() {
  local f="$TARGET/.mcp.json" out tmp
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: strip himmel's graphify server from $f"
    return 0
  fi
  [[ -s "$f" ]] || return 0
  jq -e '(.mcpServers.graphify.command? // "") | test("(^|/)graphify-mcp$")' "$f" >/dev/null 2>&1 || return 0
  out="$(jq 'del(.mcpServers.graphify) | if (.mcpServers | length) == 0 then del(.mcpServers) else . end' "$f")" || return 1
  if [[ "$out" == "{}" ]]; then
    rm -f "$f" || return 1
    echo "  .mcp.json: removed (it held only himmel's graphify server)"
  else
    tmp="$(mktemp "$f.stripmcp.XXXXXX")" || return 1
    # prim-ok: the temp is a cp -p copy of the target in the same directory, so the rename is atomic and keeps its mode
    if ! { cp -p "$f" "$tmp" && printf '%s\n' "$out" > "$tmp" && mv "$tmp" "$f"; }; then
      rm -f "$tmp"
      return 1
    fi
    echo "  .mcp.json: removed himmel's graphify server"
  fi
}

station_env_step() {
  local shared="$TARGET/.claude/settings.json" local_f="$TARGET/.claude/settings.local.json" key val tmp base
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: copy the himmel.conf station keys into $local_f, then strip them from $shared"
    return 0
  fi
  local except=()
  if [[ "$HANDOVER_MODE" == "inline" ]] || { [[ -f "$TARGET/.env" ]] && grep -qE '^[[:space:]]*HANDOVER_DIR=' "$TARGET/.env"; }; then
    except=(--except HANDOVER_DIR)
  fi
  bash "$HIMMEL_ROOT/scripts/lib/station-env.sh" write ${except[@]+"${except[@]}"} "$local_f" || return 1
  [[ "$TARGET" -ef "$HIMMEL_ROOT" ]] && return 0
  [[ -s "$shared" ]] || return 0
  for key in $(bash "$HIMMEL_ROOT/scripts/lib/station-env.sh" keys); do
    jq -e --arg k "$key" '(.env | type) == "object" and (.env | has($k))' "$shared" >/dev/null 2>&1 || continue
    val=$(jq -r --arg k "$key" '.env[$k] // empty | strings' "$shared") || return 1
    if [[ -n "$val" ]] && [[ " ${except[*]+${except[*]}} " != *" $key "* ]] \
      && ! jq -e --arg k "$key" '(.env | type) == "object" and (.env | has($k))' "$local_f" >/dev/null 2>&1; then
      tmp=$(mktemp "$local_f.stationenv.XXXXXX") || return 1
      if [[ -f "$local_f" ]]; then cp -p "$local_f" "$tmp" || { rm -f "$tmp"; return 1; }; fi
      base='{}'
      if [[ -s "$local_f" ]]; then base=$(jq -ce 'select(type == "object")' "$local_f") || { rm -f "$tmp"; return 1; }; fi
      jq -n --argjson b "$base" --arg k "$key" --arg v "$val" '$b | .env[$k] = $v' > "$tmp" || { rm -f "$tmp"; return 1; }
      if [[ "$( { [[ -s "$local_f" ]] && jq -cS . "$local_f"; } || echo '{}')" != "$(printf '%s' "$base" | jq -cS .)" ]]; then
        rm -f "$tmp"
        echo "  WARNING: $local_f changed while moving env.$key -- re-run adopt" >&2
        return 1
      fi
      # prim-ok: the temp is a cp -p copy of the target in the same directory, so the rename is atomic and keeps its mode
      if ! mv "$tmp" "$local_f"; then
        rm -f "$tmp"
        return 1
      fi
      echo "  moved env.$key from $shared to $local_f (himmel.conf does not set it)"
    fi
    case "$key" in
      HIMMEL_REPO) bash "$HIMMEL_ROOT/scripts/lib/unwire-himmel-repo.sh" "$shared" ;;
      LUNA_VAULT_PATH) bash "$HIMMEL_ROOT/scripts/lib/unwire-luna-vault.sh" "$shared" ;;
      HANDOVER_DIR) bash "$HIMMEL_ROOT/scripts/lib/unwire-handover-dir.sh" "$shared" ;;
    esac || return 1
  done
}

GIVEN_ITEMS=()

record_given_project() {
  if [[ "${NODE_AVAILABLE:-1}" -eq 0 ]]; then
    echo "  given projects: skipping the list (node not found); list it later with: node $HIMMEL_ROOT/scripts/himmelctl/lib/state.js add-target $TARGET"
    return 0
  fi
  if [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: list $TARGET as a given project (items: ${GIVEN_ITEMS[*]})"
    return 0
  fi
  local items
  items=$(IFS=,; printf '%s' "${GIVEN_ITEMS[*]}")
  if ! node "$HIMMEL_ROOT/scripts/himmelctl/lib/state.js" add-target "$TARGET" --items "$items"; then
    echo "  WARNING: $TARGET was not listed as a given project (see above)" >&2
  fi
}

claude_critic_row() {
  local route model effort
  if command -v node >/dev/null 2>&1; then
    route=$(node "${ADOPT_ROUTE_MJS:-$HIMMEL_ROOT/scripts/lanes/route.mjs}" ask --kind judge --no-lanes 2>/dev/null) || return 1
  else
    route=$(jq -c '.claude_floor // empty' "$HIMMEL_ROOT/scripts/handover/critics.json" 2>/dev/null) || return 1
  fi
  model=$(printf '%s' "$route" | jq -r '.model // empty' 2>/dev/null) || return 1
  effort=$(printf '%s' "$route" | jq -r '.effort // empty' 2>/dev/null) || return 1
  [[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$effort" =~ ^[a-z]+$ ]] || return 1
  printf '{ "slug": "claude", "model": "%s", "provider": "claude-subscription", "effort": "%s", "mode": "hard" }' "$model" "$effort"
}

keep_history() {
  command -v claude >/dev/null 2>&1 || return 0
  settings_keep_history "$(claude_config_dir)/settings.json" "$DRY_RUN" \
    || echo "  WARNING: the session history period was not set; without it Claude Code deletes sessions after 30 days." >&2
}

end_record() {
  if [[ $1 -eq 0 ]]; then prov_end ok; else prov_end failed; fi || true
}

do_core() {
  chain_floor_install_gate adopt.sh "$DRY_RUN" || exit 1
  print_machine_footprint
  require_tools
  keep_history
  if [[ "$SCOPE" == "project" ]]; then
    plan_codex
    plan_antigravity
    snapshot_user_edits
    remember_written
    trap 'INSTALL_RC=$?; release_index_lock; [[ $INSTALL_RC -eq 0 ]] || mark_install_pending; end_record "$INSTALL_RC"' EXIT
    local -a private=(.claude/settings.local.json .claude/worktrees/ .env .single-writer)
    [[ "$CODEX_STATE" != ready ]] || private+=(.claude/logs/)
    ensure_git_exclude "${private[@]}" || exit 1
    copy_portable
    writes scripts/ci/ci-trust-paths.txt seed_merge_trust_paths
    writes scripts/cr/critics.local.json seed_claude_only_critics
    local merge_container_created=true
    if [[ -s "$TARGET/.claude/settings.json" ]]; then
      merge_container_created=$(jq '.hooks.PreToolUse == null' "$TARGET/.claude/settings.json")
    fi
    if [[ "$TARGET" -ef "$HIMMEL_ROOT" ]]; then
      echo "  himmel tree: its shared .claude/settings.json is left as it is (A25)"
      GIVEN_ITEMS+=(wiring-pretooluse)
    else
      # shellcheck disable=SC2016
      writes .claude/settings.json wires_settings wire_pretooluse_hooks "$TARGET/.claude/settings.json" '$CLAUDE_PROJECT_DIR' "$DRY_RUN"
      GIVEN_ITEMS+=(wiring-pretooluse)
      writes .claude/settings.json wire_merge_gate "$merge_container_created"
    fi
    if [[ "$CODEX_STATE" == ready ]]; then writes "$CODEX_HOOKS" place_codex_hooks || CODEX_STATE=failed; fi
    if [[ "$ANTIGRAVITY_STATE" == ready ]]; then writes "$ANTIGRAVITY_HOOKS" place_antigravity_hooks || ANTIGRAVITY_STATE=failed; fi
    local local_absent=0
    [[ -e "$TARGET/.claude/settings.local.json" || -L "$TARGET/.claude/settings.local.json" ]] || local_absent=1
    wire_local_trio
    wire_sessionstart_hook "$TARGET/.claude/settings.local.json" "$HIMMEL_ROOT" "inject-initiative.sh" "$DRY_RUN"
    if [[ $local_absent -eq 1 && $DRY_RUN -eq 0 && -f "$TARGET/.claude/settings.local.json" ]]; then
      prov_record create file "$TARGET/.claude/settings.local.json" --scope project --class code \
        --row project-settings --writer adopt.sh --pre-absent --post-file "$TARGET/.claude/settings.local.json" \
        || echo "  warning: provenance record failed for $TARGET/.claude/settings.local.json" >&2
    fi
    echo "  worktree commands: bash $TARGET/scripts/worktree.sh feat/slug"
  else
    wire_pretooluse_hooks "$HOME/.claude/settings.json" "$HIMMEL_ROOT" "$DRY_RUN"
    wire_sessionstart_hook "$HOME/.claude/settings.json" "$HIMMEL_ROOT" "inject-initiative.sh" "$DRY_RUN"
    echo "  worktree commands run from the himmel clone: bash $HIMMEL_ROOT/scripts/worktree.sh feat/slug"
  fi
  if [[ "$SCOPE" == "user" && "$WITH_USER_RULES" == 1 ]]; then
    local rules_template="$HIMMEL_ROOT/docs/setup/user-scope-claude-md-template.md"
    wire_user_claude_md "$rules_template" "$HOME/.claude/CLAUDE.md" || echo "WARN: could not install optional Claude user rules; continuing adoption." >&2
    wire_user_claude_md "$rules_template" "$HOME/.codex/AGENTS.md" || echo "WARN: could not install optional Codex user rules; continuing adoption." >&2
    wire_user_gemini_md "$rules_template" || echo "WARN: could not install optional Gemini user rules; continuing adoption." >&2
  fi
  install_precommit_hooks || exit $?
  [[ $SKIP_HOOKS -eq 0 && -e "$TARGET/.git" ]] && GIVEN_ITEMS+=(pre-commit-hooks)
  if [[ "$SCOPE" == "project" ]]; then writes .claude/settings.json install_plugins; else install_plugins; fi
  if [[ $WITH_GUARD_PLUGIN -eq 1 ]]; then wire_guard_plugin; fi
  if [[ $WITH_JIRA -eq 1 ]]; then build_jira_cli; fi
  if [[ $WITH_QMD -eq 1 ]]; then wire_qmd_core; fi
  note_unrefreshed_opt_ins
  wire_statusline_core
  GIVEN_ITEMS+=(wiring-statusline)
  wire_himmel_repo_core
  write_standalone_bundle_core
  if [[ $FILL_ENV -eq 1 ]]; then fill_env_core; fi
  if [[ "$SCOPE" == "project" ]]; then
    writes .worktreeinclude ensure_worktreeinclude
    writes .claude/settings.json strip_shared_station_items || echo "  WARNING: the shared settings strip did not complete; re-run adopt" >&2
    strip_mcp_json_graphify || echo "  WARNING: the .mcp.json graphify strip did not complete; re-run adopt" >&2
    commit_install
    given_items_from_files
    record_given_project
  fi
}

given_items_from_files() {
  [[ $DRY_RUN -eq 1 ]] && return 0
  if [[ "${CLAUDE_AVAILABLE:-1}" -ne 0 ]]; then
    GIVEN_ITEMS+=(claude-plugins-pluginSet himmel-ops-plugin)
  fi
  return 0
}

do_luna() {
  local dest="$1"
  echo "──── Scaffolding luna vault → $dest ────"
  if [[ -e "$dest" && $DRY_RUN -ne 1 ]]; then
    echo "  $dest already exists — skipping copy (re-run the vault's own setup to update)"
  else
    run mkdir -p "$(dirname "$dest")"
    run cp -R "$HIMMEL_ROOT/templates/luna-second-brain" "$dest"
  fi
  wire_luna_vault_path "$dest"
  wire_handover_dir_luna "$dest"
  if [[ "${BUN_AVAILABLE:-1}" -eq 0 ]]; then
    echo "  qmd: skipping luna collection registration (bun not found)"
  elif [[ $DRY_RUN -eq 1 ]]; then
    echo "DRY: qmd_register_collection $dest luna"
  elif has_qmd; then
    qmd_register_collection "$dest" luna || true
  else
    echo "  qmd: skipping luna collection registration (qmd not installed)"
  fi
  echo "  next: cd \"$dest\" && bash scripts/setup.sh   (idempotent; prints the plugin-install commands)"
}

_dry_note=""; [[ $DRY_RUN -eq 1 ]] && _dry_note=" (dry-run)"
echo "==> himmel adopt — profile=$PROFILE scope=$SCOPE${_dry_note}"
if [[ "$SCOPE" == project ]] && ! copy_dir_inside_target "$TARGET/.claude"; then
  echo "ERROR: $TARGET/.claude is a symlink that leads outside the target, so nothing was changed. Replace the link with a folder and run adopt again." >&2
  exit 1
fi
if [[ $REPAIR_MATCHERS -eq 1 ]]; then
  repair_matchers || exit 1
  echo "──── Done ────"
  exit 0
fi
if [[ $ONLY_HOOKS -eq 1 ]]; then
  require_commands git
  install_precommit_hooks || exit $?
  copy_refused_exit
  echo "──── Done ────"
  exit 0
fi
case "$PROFILE" in
  core) do_core ;;
  luna) if [[ $LUNA_TARGET_SET -eq 1 ]]; then do_luna "$LUNA_TARGET"; else do_luna "$TARGET"; fi; keep_history ;;
  all)  do_core; do_luna "$LUNA_TARGET" ;;
esac
if [[ "$SCOPE" == project ]]; then
  station_env_step || echo "  WARNING: the station keys were not copied from himmel.conf; re-run adopt" >&2
  reseed_worktrees
fi
copy_refused_exit
if [[ $QMD_READY -eq 1 ]]; then
  echo "Local search uses small local models. To change them: bash $HIMMEL_ROOT/scripts/luna/qmd-embed-model.sh set gemma|qwen|remote"
fi
if [[ "$SCOPE" == project && "$PROFILE" != luna ]]; then say_agent_checks; fi
echo "──── Done ────"
