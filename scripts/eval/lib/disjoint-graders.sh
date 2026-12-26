#!/usr/bin/env bash
# scripts/eval/lib/disjoint-graders.sh - vendor-disjoint grader selection for the eval harnesses (source it).
DG_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

dg_vendor() {
  local id out rc=0
  id="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
  case "$id" in
    claude|anthropic|claude-floor) echo anthropic; return 0 ;;
    codex|openai|openai-api) echo openai; return 0 ;;
    antigravity|gemini|gemini-api|google) echo google; return 0 ;;
    grok|cursor|xai) echo xai; return 0 ;;
    copilot) echo github; return 0 ;;
    coderabbit) echo coderabbit; return 0 ;;
    '') return 1 ;;
  esac
  out="$(node "$DG_HERE/../../lib/model-family.cjs" family "$id" 2>/dev/null)" || rc=$?
  case "$rc" in
    0) [ -n "$out" ] && { printf '%s\n' "$out"; return 0; }; return 1 ;;
    3) case "$id" in */*) printf '%s\n' "${id%%/*}"; return 0 ;; *) return 1 ;; esac ;;
    *) return 1 ;;
  esac
}

dg_pool() {
  printf 'claude\tnative\t%s\n' "${LQ_GRADER_CLAUDE_MODEL:-claude-opus-5-6}"
  printf 'openai-api\topenai-api\t%s\n' "${LQ_GRADER_OPENAI_MODEL:-gpt-6.3-astra}"
  printf 'gemini-api\tgemini-api\t%s\n' "${LQ_GRADER_GEMINI_MODEL:-gemini-4-carbon}"
}

dg_pick() {
  local s sv gv slug lane model picked=0 blocked=" "
  [ $# -ge 1 ] || { echo "disjoint-graders: no subject to pick graders against" >&2; return 64; }
  for s in "$@"; do
    sv="$(dg_vendor "$s")" || { echo "disjoint-graders: cannot map subject '$s' to a vendor" >&2; return 64; }
    blocked="$blocked$sv "
  done
  while IFS=$'\t' read -r slug lane model; do
    gv="$(dg_vendor "$slug")" || continue
    case "$blocked" in *" $gv "*) continue ;; esac
    printf '%s\t%s\t%s\n' "$slug" "$lane" "$model"
    picked=$((picked + 1))
    [ "$picked" -lt 2 ] || return 0
  done < <(dg_pool)
  echo "disjoint-graders: fewer than two graders are vendor-disjoint from the subject(s) $*" >&2
  return 64
}

dg_refuse() {
  local role="$1" g="$2" gv sv s; shift 2
  gv="$(dg_vendor "$g")" || { echo "disjoint-graders: cannot map '$g' to a vendor" >&2; return 64; }
  for s in "$@"; do
    sv="$(dg_vendor "$s")" || { echo "disjoint-graders: cannot map '$s' to a vendor" >&2; return 64; }
    if [ "$gv" = "$sv" ]; then
      echo "disjoint-graders: $role '$g' is the same vendor ($gv) as '$s'; pick a grader from another vendor" >&2
      return 64
    fi
  done
  return 0
}
