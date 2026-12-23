#!/usr/bin/env bash
# claude-lane.sh — lane seam for headless `claude` spawn sites.
# Source it, then: claude_lane_resolve <repo-root>
# Sets CLAUDE_LANE_CMD (array) to the command a site execs in place of `claude`:
#   HIMMEL_CLAUDE_LANE unset / empty / native -> claude            (today's argv, unchanged)
#   openrouter                                -> <repo>/scripts/claude-openrouter
# Anything else refuses (rc 2) — never a silent fallback to native. The lane
# launchers exec `claude "$@"`, so a site keeps its own flags, permission mode
# and --output-format json parsing. claude_lane_resolve does NO egress check:
# claude-openrouter classifies the corpus by cwd, while the wired sites run
# claude from a TMPDIR scratch cwd, so the launcher does not see the reviewed repo.
# A site that reviews a repo therefore calls claude_lane_egress <reviewed-repo>
# after it: it classifies that repo and asks the egress matrix.
# bash 3.2-safe.
# shellcheck disable=SC2034  # CLAUDE_LANE_CMD is read by the sourcing site
claude_lane_resolve() {
  local root="${1:?claude_lane_resolve: repo root required}"
  case "${HIMMEL_CLAUDE_LANE:-native}" in
    native)     CLAUDE_LANE_CMD=(claude) ;;
    openrouter) CLAUDE_LANE_CMD=("$root/scripts/claude-openrouter") ;;
    *)
      echo "claude-lane: unknown HIMMEL_CLAUDE_LANE='${HIMMEL_CLAUDE_LANE}' (valid: native, openrouter) - refusing, no fallback" >&2
      return 2 ;;
  esac
}

_CLAUDE_LANE_DIR="${BASH_SOURCE[0]%/*}"

claude_lane_egress() {
  local dir="${1:?claude_lane_egress: reviewed repo required}" lane="${HIMMEL_CLAUDE_LANE:-native}"
  local prov corpus="" d prev list line v lroot="" hroot hd out verdict root
  case "$lane" in
    native) return 0 ;;
    openrouter) prov=openrouter ;;
    *) echo "claude-lane: unknown HIMMEL_CLAUDE_LANE='$lane' - refusing" >&2; return 2 ;;
  esac
  dir="$(cd -P "$dir" 2>/dev/null && pwd -P)" || {
    echo "claude-lane: REFUSED - cannot resolve the reviewed repo for the $lane lane (fail closed)" >&2; return 3; }
  d="$dir"; prev=""
  while [ "$d" != "$prev" ]; do
    if [ -e "$d/.salus" ] || [ -e "$d/.salus-profile" ]; then corpus=salus; break; fi
    [ -d "$d/.obsidian" ] && corpus=luna-personal
    prev="$d"; d="${d%/*}"; [ -n "$d" ] || d=/
  done
  if [ "$corpus" != salus ]; then
    # shellcheck source=../guardrails/phi-egress-lib.sh
    . "$_CLAUDE_LANE_DIR/../guardrails/phi-egress-lib.sh" 2>/dev/null || {
      echo "claude-lane: REFUSED - cannot load the PHI guard lib (fail closed)" >&2; return 3; }
    for list in phi-roots egress-denylist; do
      list="${CLAUDE_GLM_CONFIG_DIR:-$HOME/.config/claude-glm}/$list"
      _guard_phi_dir_provable "${list%/*}" || {
        echo "claude-lane: REFUSED - the folder of guard config $list cannot be proven (fail closed)" >&2; return 3; }
      [ -e "$list" ] || [ -L "$list" ] || continue
      if ! { [ -f "$list" ] && [ -r "$list" ]; }; then
        echo "claude-lane: REFUSED - guard config $list is unreadable (fail closed)" >&2; return 3
      fi
      while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        [ -n "$line" ] || continue
        if [ "$line" = "${line%%[!/]*}" ]; then corpus=salus; continue; fi
        line="${line%/}"
        case "$dir/" in "$line"/*) corpus=salus ;; esac
        line="$(cd -P "$line" 2>/dev/null && pwd -P)" || continue
        case "$dir/" in "$line"/*) corpus=salus ;; esac
      done < "$list"
    done
  fi
  if [ "$corpus" != salus ]; then
    for v in "${LUNA_VAULT:-}" "${LUNA_VAULT_PATH:-}"; do
      [ -n "$v" ] || continue
      lroot="$(cd -P "$v" 2>/dev/null && pwd -P)" || {
        echo "claude-lane: REFUSED - the luna vault \"$v\" cannot be resolved (LUNA_VAULT/LUNA_VAULT_PATH set but not a usable directory; fail closed)" >&2; return 3; }
      case "$dir/" in
        "$lroot/Clippings/"*) [ -n "$corpus" ] || corpus=luna-clippings ;;
        "$lroot/"*) corpus=luna-personal ;;
      esac
    done
    hd="$(cd "$_CLAUDE_LANE_DIR" 2>/dev/null || exit 1; { . ./load-dotenv.sh && load_dotenv HANDOVER_DIR; } >/dev/null 2>&1; . ./handover-path.sh 2>/dev/null || exit 1
      if [ -n "${HANDOVER_DIR:-}" ]; then handover_root 2>/dev/null || exit 4; else handover_root 2>/dev/null || true; fi)" || {
      echo "claude-lane: REFUSED - the handover root cannot be resolved (HANDOVER_DIR set but not a usable directory, or the lib is unreadable; fail closed)" >&2; return 3; }
    hroot=""
    if [ -n "$hd" ]; then
      hroot="$(cd -P "$hd" 2>/dev/null && pwd -P)" || {
        echo "claude-lane: REFUSED - the handover root \"$hd\" cannot be resolved (fail closed)" >&2; return 3; }
    fi
    if [ -n "$hroot" ] && [ "${corpus#luna-}" = "$corpus" ]; then
      case "$dir/" in "$hroot/"*) corpus=handover-state ;; esac
    fi
  fi
  if [ -z "$corpus" ]; then
    root="$(cd -P "$_CLAUDE_LANE_DIR/../.." 2>/dev/null && pwd -P)" || root=""
    if [ -n "$root" ] && . "$_CLAUDE_LANE_DIR/git-clean.sh" 2>/dev/null; then
      lroot="$(git_clean -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || lroot=""
      hd="$(git_clean -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || hd=""
      if [ -n "$lroot" ] && [ "$lroot" = "$hd" ]; then corpus=himmel-code; fi
    fi
    if [ -z "$corpus" ]; then
      echo "claude-lane: REFUSED - the reviewed repo is in no known corpus (not in the git repository of ${root:-the himmel checkout}); the egress matrix denies an unclassified corpus, so the $lane lane would send the review pack somewhere unvetted" >&2
      return 3
    fi
  fi
  if [ -n "$corpus" ]; then
    out="$(node "$_CLAUDE_LANE_DIR/../guardrails/egress-matrix-eval.mjs" "$corpus" "$prov" inference 2>/dev/null)" || out=""
    verdict="${out%%$'\t'*}"
    case "$verdict" in
      allow) ;;
      *) echo "claude-lane: REFUSED - the reviewed repo is corpus \"$corpus\" and the egress matrix says \"${verdict:-unevaluable}\" for provider \"$prov\" at purpose inference (${out#*$'\t'}) - the $lane lane would send the review pack there" >&2
         return 3 ;;
    esac
  fi
  [ "$lane" != openrouter ] || export CLAUDE_OPENROUTER_CWD="$dir"
  return 0
}
