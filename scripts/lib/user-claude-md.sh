# shellcheck shell=bash
# scripts/lib/user-claude-md.sh
#
# wire_user_claude_md appends the "working principles" block to a rule file.

_HIMMEL_USER_CLAUDE_MD_MARKER="HIMMEL:working-principles"
_UCM_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_HIMMEL_USER_CLAUDE_MD_HEURISTIC="simplicity first"

_ucm_record_block() {
  local target="$1" payload="$2" created="$3" line_end_added="$4" row=user-claude-md fallback="uninstall falls back to the template check"
  command -v prov_record >/dev/null 2>&1 || return 0
  case "${target##*/}" in AGENTS.md) row=user-agents-md ;; GEMINI.md) row=user-gemini-md; fallback="uninstall will keep it" ;; esac
  prov_record insert block "$target" --unit himmel-working-principles --scope user --class code \
    --row "$row" --writer adopt.sh --field "marker=\"${_HIMMEL_USER_CLAUDE_MD_MARKER}\"" \
    --field "file_created=$created" --field "line_end_added=$line_end_added" --post-text "$payload" \
    || echo "  warning: provenance record failed for $target ($fallback)" >&2
  return 0
}

_ucm_publish_block() (
  local target="$1" payload="$2" original_sum="$3" dir work staged copied_sum live_sum
  dir=$(dirname "$target") || return 1
  work=$(mktemp -d "$dir/.himmel-user-rules.XXXXXX") || return 1 # prim-ok: link and rename need the destination filesystem
  staged="$work/${target##*/}"
  trap 'rm -f -- "$staged"; rmdir -- "$work"' EXIT
  umask 077
  trap 'exit 1' HUP INT TERM
  if [ -n "$original_sum" ]; then
    cp -p -- "$target" "$staged" || return 1
    copied_sum=$(cksum < "$staged") && [ "$copied_sum" = "$original_sum" ] || return 1
    printf '\n' >> "$staged" || return 1
  fi
  printf '%s\n' "$payload" >> "$staged" || return 1
  if [ -z "$original_sum" ]; then
    [ ! -L "$dir" ] && ln "$staged" "$dir/" || return 1
  else
    [ -f "$target" ] && [ ! -L "$target" ] && [ ! -L "${target%/*}" ] || return 1
    live_sum=$(cksum < "$target") && [ "$live_sum" = "$original_sum" ] || return 1 # read-sink-ok: fixed opt-in Claude/Codex/Gemini rule file; compare local checksums to preserve personal edits
    mv -f -- "$staged" "$dir/" || return 1
  fi
)

wire_user_claude_md() {
  local template="$1" target="$2"

  if [ ! -f "$template" ]; then
    echo "  user CLAUDE.md: template not found at $template — skipping." >&2
    return 0
  fi

  local payload
  payload="$(sed -n "/<!-- BEGIN ${_HIMMEL_USER_CLAUDE_MD_MARKER} -->/,/<!-- END ${_HIMMEL_USER_CLAUDE_MD_MARKER} -->/p" "$template")"
  if [ -z "$payload" ]; then
    echo "  user CLAUDE.md: markers not found in $template — skipping." >&2
    return 0
  fi
  case "$payload" in
    *"<!-- END ${_HIMMEL_USER_CLAUDE_MD_MARKER} -->") ;;
    *)
      echo "  user CLAUDE.md: $template has a BEGIN marker with no END marker — skipping (refusing to append an unbounded extract)." >&2
      return 0
      ;;
  esac

  if [ -L "$target" ] || [ -L "${target%/*}" ] || { [ -e "$target" ] && [ ! -f "$target" ]; }; then
    echo "  user rules: kept $target; install into a regular file or compare $template manually." >&2
    return 0
  fi
  if [ -f "$target" ]; then
    local original_sum
    original_sum=$(cksum < "$target") || return 1 # read-sink-ok: fixed opt-in Claude/Codex/Gemini rule file; compare local checksums to preserve personal edits
    local unwire="$_UCM_LIB_DIR/unwire-user-claude-md.sh" ext ext_rc=0
    if [ ! -f "$unwire" ]; then
      echo "  user CLAUDE.md: $unwire not found — leaving $target unchanged" >&2
      return 0
    fi
    ext="$(bash "$unwire" --extract "$target" 2>/dev/null)" || ext_rc=$?
    case "$ext_rc" in
      0)
        if [ "$ext" = "$payload" ]; then
          echo "  user rules: working-principles block already present — skipping ($target)"
        else
          echo "  user rules: kept the existing block in $target. Compare $template to merge any updates."
        fi
        return 0
        ;;
      3) ;;
      *)
        echo "  user CLAUDE.md: the himmel marker lines in $target cannot be told apart from text (duplicate, inside an open code fence, CRLF, or BEGIN without END) — leaving it unchanged" >&2
        return 0
        ;;
    esac
    if [ ! -w "$target" ]; then
      echo "  user rules: kept read-only $target. Compare $template to add any rules manually." >&2
      return 0
    fi
    if grep -qi "$_HIMMEL_USER_CLAUDE_MD_HEURISTIC" "$target"; then
      echo "  user CLAUDE.md: no marker, but looks like working principles are already stated by hand (heuristic match on '$_HIMMEL_USER_CLAUDE_MD_HEURISTIC') — skipping, not appending; the current block is in $template ($target)"
      return 0
    fi
    if [ "${DRY_RUN:-0}" = "1" ]; then
      echo "DRY: append working-principles block → $target"
      return 0
    fi
    local line_end_added=false
    if [ -n "$(tail -c 1 "$target" | env LC_ALL=C tr '\000' x)" ]; then line_end_added=true; fi
    if [ "$(tail -c 1 "$target" | env LC_ALL=C tr -d '\000')" = $'\r' ]; then line_end_added='"after-cr"'; fi
    _ucm_publish_block "$target" "$payload" "$original_sum" || return 1
    _ucm_record_block "$target" "$payload" false "$line_end_added"
    echo "  user CLAUDE.md: appended working-principles block → $target"
    return 0
  fi

  if [ "${DRY_RUN:-0}" = "1" ]; then
    echo "DRY: create $target with working-principles block"
    return 0
  fi
  mkdir -p "$(dirname "$target")" || return 1
  _ucm_publish_block "$target" "$payload" "" || return 1
  _ucm_record_block "$target" "$payload" true false
  echo "  user CLAUDE.md: created $target with working-principles block"
}

wire_user_gemini_md() {
  local template="$1" dir="$HOME/.gemini"
  if ! command -v gemini >/dev/null 2>&1 && ! command -v agy >/dev/null 2>&1 \
      && [ ! -d "${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity" ] && [ ! -d "$dir" ]; then
    return 0
  fi
  if [ -L "$dir" ] || [ -L "$dir/GEMINI.md" ] || { [ -e "$dir/GEMINI.md" ] && [ ! -f "$dir/GEMINI.md" ]; }; then
    echo "  Gemini user rules: keep $dir/GEMINI.md as a regular file; left unchanged." >&2
    return 0
  fi
  if [ -f "$dir/AGENTS.md" ] && grep -Fq "<!-- BEGIN $_HIMMEL_USER_CLAUDE_MD_MARKER -->" "$dir/AGENTS.md"; then
    echo "  Gemini user rules: a working-principles block already exists in $dir/AGENTS.md. Move it to GEMINI.md to share it with standalone Gemini CLI." >&2
    return 0
  fi
  wire_user_claude_md "$template" "$dir/GEMINI.md"
}
