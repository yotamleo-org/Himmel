#!/usr/bin/env bash
# unwire-user-claude-md.sh -- strip himmel's "working principles" block from a
# user-scope rule file (the inverse of wire_user_claude_md in user-claude-md.sh).
# Usage: unwire-user-claude-md.sh [--file-created yes|no] [--line-end-added yes|no|after-cr] [--only-block <text>] <rule-file> [dry_run]
set -euo pipefail

_UNWIRE_UCM_MARKER="HIMMEL:working-principles"

_ucm_scan() {
  awk -v b="<!-- BEGIN ${_UNWIRE_UCM_MARKER} -->" -v e="<!-- END ${_UNWIRE_UCM_MARKER} -->" '
    BEGIN { nb = 0; ne = 0; lb = 0; le = 0; crlf = 0; fm = 0; fc = ""; fl = 0 }
    {
      if (match($0, /^ ? ? ?(```+|~~~+)/)) {
        run = substr($0, RSTART, RLENGTH); sub(/^ */, "", run)
        ch = substr(run, 1, 1); n = length(run); rest = substr($0, RSTART + RLENGTH)
        if (fc == "") { if (ch == "~" || rest !~ /`/) { fc = ch; fl = n; next } }
        else if (ch == fc && n >= fl && rest ~ /^[ \t\r]*$/) { fc = ""; fl = 0; fm = 0; next }
      }
      if (fc != "") { if ($0 == b || $0 == e || $0 == b "\r" || $0 == e "\r") fm++; next }
      if ($0 == b) { nb++; if (!lb) lb = NR; next }
      if ($0 == e) { ne++; if (!le) le = NR; next }
      if ($0 == b "\r" || $0 == e "\r") crlf++
    }
    END { printf "%d %d %d %d %d %d %d\n", nb, ne, lb, le, crlf, (fc != ""), fm }
  ' < "$1"
}

unwire_ucm_probe() {
  local target="$1" scan nb ne lb le crlf openfence fm
  [ -f "$target" ] || return 0
  scan=$(_ucm_scan "$target" 2>/dev/null) || return 1
  read -r nb ne lb le crlf openfence fm <<< "$scan"
  [ "$openfence" -eq 1 ] || fm=0
  [ "$((nb + ne + crlf + fm))" -eq 0 ] || return 3
  return 0
}

unwire_ucm_extract() {
  local target="$1" scan nb ne lb le crlf openfence fm
  [ -f "$target" ] || return 3
  scan=$(_ucm_scan "$target" 2>/dev/null) || return 1
  read -r nb ne lb le crlf openfence fm <<< "$scan"
  if [ "$openfence" -eq 1 ] && [ "$fm" -gt 0 ]; then return 1; fi
  [ "$crlf" -eq 0 ] || return 1
  if [ "$nb" -eq 0 ] && [ "$ne" -eq 0 ]; then return 3; fi
  if [ "$nb" -ne 1 ] || [ "$ne" -ne 1 ] || [ "$lb" -gt "$le" ]; then return 1; fi
  sed -n "${lb},${le}p" "$target"
}

_ucm_same_bytes() {
  local nul one two
  for nul in '\001' '\002'; do
    one=$(env LC_ALL=C tr '\000' "$nul" < "$1" && echo x) && two=$(env LC_ALL=C tr '\000' "$nul" < "$2" && echo x) && [ "$one" = "$two" ] || return 1
  done
}

_ucm_still_as_read() {
  if _ucm_same_bytes "$as_read" "$1"; then return 0; fi
  echo "unwire-user-claude-md: $target was changed while its himmel block was being removed -- left untouched, run the uninstall again" >&2
  return 1
}

_ucm_move() {
  local how="$1" from="$2" to="$3" inside="$3/${2##*/}"
  [ ! -d "$to" ] || return 1
  if [ "$how" = -n ] && { [ -e "$to" ] || [ -L "$to" ]; }; then return 1; fi
  mv "$how" -- "$from" "$to" || true # prim-ok: same folder; whether it worked is read from the result below
  if [ -d "$to" ]; then
    [ ! -e "$inside" ] || mv -n -- "$inside" "$from" || true # prim-ok: takes this run's own file out of a folder that appeared meanwhile
    return 1
  fi
  [ ! -e "$from" ]
}

_ucm_take_aside() {
  trap '' HUP INT TERM
  aside=$(mktemp "$target.himmel-removing.XXXXXX") || return 1
  mv -f -- "$target" "$aside" || { rm -f -- "$aside"; return 1; } # prim-ok: a rename in the same folder onto this run's own empty file, so an edit that comes late moves along
  if _ucm_still_as_read "$aside"; then return 0; fi
  _ucm_move -n "$aside" "$target" || echo "unwire-user-claude-md: $target was written anew meanwhile; the version before it is at $aside" >&2
  return 1
}

_ucm_can_swap() {
  local links dir
  dir=$(dirname -- "$target") && [ -w "$dir" ] && [ ! -L "$target" ] && [ -w "$target" ] && [ -O "$target" ] || return 1
  if [ -e "$backup" ] && [ ! -w "$backup" ]; then return 1; fi
  links=$(find "$target" -prune -links +1 2>/dev/null) && [ -z "$links" ]
}

unwire_user_claude_md() (
  local target="$1" dry="${2:-0}" file_created="${3:-}" line_end_added="${4:-no}" only_block="${5:-}" work as_read total aside="" staged="" cr_is_users=no
  local scan nb ne lb le crlf openfence fm start tmp backup _ucm_links _ucm_delete_empty
  case "$file_created" in
    ""|yes|no) ;;
    *)
      echo "unwire-user-claude-md: invalid --file-created value: $file_created (want yes or no)" >&2
      return 2
      ;;
  esac
  if [ ! -f "$target" ]; then
    echo "  no $target -- nothing to strip"
    return 0
  fi
  if [ "$line_end_added" = after-cr ]; then line_end_added=yes; cr_is_users=yes; fi
  backup="$target.himmel-uninstall-backup"
  work=$(mktemp -d -t unwire-ucm.XXXXXX) || return 1 # prim-ok: the uninstall bundle ships without prim.sh
  trap 'rm -rf "$work"' EXIT
  as_read="$work/as-read"; tmp="$work/stripped"
  if ! { cat < "$target" > "$as_read" && scan=$(_ucm_scan "$as_read"); } 2>/dev/null; then
    echo "unwire-user-claude-md: cannot read $target -- left untouched" >&2
    return 1
  fi
  read -r nb ne lb le crlf openfence fm <<< "$scan"
  if [ "$openfence" -eq 1 ] && [ "$fm" -gt 0 ]; then
    echo "unwire-user-claude-md: $target opens a code fence that never closes, so a marker line cannot be told from quoted text -- refusing to guess; close the fence or remove the block by hand" >&2
    return 1
  fi
  if [ "$crlf" -gt 0 ]; then
    echo "unwire-user-claude-md: $target carries himmel marker lines with CRLF line endings (himmel writes LF; an editor converted the file) -- refusing to edit a file whose bytes are not the ones install wrote; remove the block by hand, or convert the file back to LF and re-run" >&2
    return 1
  fi
  if [ "$nb" -eq 0 ] && [ "$ne" -eq 0 ]; then
    echo "  no himmel working-principles block in $target -- nothing to strip"
    return 0
  fi
  if [ "$nb" -ne 1 ] || [ "$ne" -ne 1 ] || [ "$lb" -gt "$le" ]; then
    echo "unwire-user-claude-md: $target has $nb BEGIN and $ne END markers$( [ "$nb" -eq 1 ] && [ "$ne" -eq 1 ] && printf ' with END above BEGIN' ) (want exactly one BEGIN then one END) -- refusing to guess; remove the block by hand" >&2
    return 1
  fi
  if [ -n "$only_block" ] && [ "$(sed -n "${lb},${le}p" "$as_read" | env LC_ALL=C tr '\000' '\001')" != "$only_block" ]; then
    echo "unwire-user-claude-md: the himmel block in $target changed since it was checked -- left untouched" >&2
    return 1
  fi
  if [ "$dry" = "1" ]; then
    echo "DRY: would strip himmel working-principles block from $target (a copy of the file as found goes to $backup first, unless the file held nothing else)"
    return 0
  fi
  start="$lb"
  if [ "$lb" -gt 1 ] && [ -z "$(sed -n "$((lb - 1))p" "$as_read")" ]; then start=$((lb - 1)); fi
  total=$(awk 'END { print NR }' "$as_read")
  if [ "$file_created" = yes ] || [ "$line_end_added" = yes ]; then start="$lb"; fi
  { { [ "$start" -le 1 ] || head -n $((start - 1)) "$as_read"; } && tail -n +$((le + 1)) "$as_read"; } > "$tmp" || return 1
  if [ "$line_end_added" = yes ] && [ "$le" -eq "$total" ] && [ -s "$tmp" ] \
      && { [ "$cr_is_users" = yes ] || [ "$(tail -c 2 "$tmp" | env LC_ALL=C tr -d '\n\000')" != $'\r' ]; }; then
    head -c "$(($(wc -c < "$tmp") - 1))" "$tmp" > "$work/no-line-end" && mv -f "$work/no-line-end" "$tmp" || return 1 # prim-ok: both in this run's own folder
  fi
  _ucm_delete_empty=0
  if [ ! -s "$tmp" ] && [ ! -L "$target" ]; then
    case "$file_created" in
      yes) _ucm_delete_empty=1 ;;
      no)  _ucm_delete_empty=0 ;;
      *)   [ "$start" -eq "$lb" ] && _ucm_delete_empty=1 ;;
    esac
  fi
  if [ "$_ucm_delete_empty" -eq 1 ]; then
    _ucm_take_aside || return 1
    rm -f -- "$aside" || return 1
    echo "  stripped working-principles block; removed $target (install created it and it held nothing else)"
    return 0
  fi
  if [ -L "$backup" ] || { [ -e "$backup" ] && [ ! -f "$backup" ]; }; then
    echo "unwire-user-claude-md: $backup already exists and is not a regular file (a symlink or a directory), so the backup cannot be written there without touching something else -- refusing; move it aside and re-run, or remove the block by hand. $target left untouched" >&2
    return 1
  fi
  if [ -f "$backup" ]; then
    if ! _ucm_links=$(find "$backup" -prune -links +1 2>/dev/null); then
      echo "unwire-user-claude-md: could not check whether $backup is a hard link (find failed), so the backup cannot be written there safely -- refusing; move it aside and re-run, or remove the block by hand. $target left untouched" >&2
      return 1
    fi
    if [ -n "$_ucm_links" ]; then
      echo "unwire-user-claude-md: $backup already exists and is a hard link to another file, so writing the backup there would overwrite that file as well -- refusing; move it aside and re-run, or remove the block by hand. $target left untouched" >&2
      return 1
    fi
  fi
  if _ucm_can_swap; then
    if ! { staged=$(mktemp "$target.himmel-new.XXXXXX") && cp -a -- "$target" "$staged" && [ -f "$staged" ] && [ ! -L "$staged" ] && cat "$tmp" > "$staged"; }; then
      [ -z "$staged" ] || rm -f -- "$staged"
      echo "unwire-user-claude-md: could not write the new version beside $target -- left untouched" >&2
      return 1
    fi
    _ucm_take_aside || { rm -f -- "$staged"; return 1; }
    if ! _ucm_move -f "$aside" "$backup"; then
      rm -f -- "$staged"
      if _ucm_move -n "$aside" "$target"; then echo "unwire-user-claude-md: could not write the backup $backup -- $target left untouched" >&2
      else echo "unwire-user-claude-md: could not write the backup $backup, and $target was written anew meanwhile; the version before it is at $aside" >&2; fi
      return 1
    fi
    if ! _ucm_move -n "$staged" "$target"; then
      rm -f -- "$staged"
      echo "unwire-user-claude-md: $target was written anew meanwhile and stays; the version before it is at $backup" >&2
      return 1
    fi
    if [ -s "$tmp" ]; then echo "  stripped working-principles block from $target (backup: $backup)"
    else echo "  stripped working-principles block; $target is empty again, as it was before install appended the block (backup: $backup)"; fi
    return 0
  fi
  if ! cp -p -- "$target" "$backup"; then
    echo "unwire-user-claude-md: could not write the backup $backup -- $target left untouched" >&2
    return 1
  fi
  _ucm_still_as_read "$target" || return 1
  if [ ! -s "$tmp" ]; then
    : > "$target" || { echo "unwire-user-claude-md: could not write $target -- the file as found is preserved at $backup" >&2; return 1; }
    echo "  stripped working-principles block; $target is empty again, as it was before install appended the block (backup: $backup)"
    return 0
  fi
  if ! cat "$tmp" > "$target"; then
    trap - EXIT
    echo "unwire-user-claude-md: could not write $target -- the stripped content is preserved at $tmp and the file as found at $backup; copy one over $target by hand" >&2
    return 1
  fi
  echo "  stripped working-principles block from $target (backup: $backup)"
)

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "${1:-}" = "--probe" ]; then
    if [ "$#" -ne 2 ]; then
      echo "usage: unwire-user-claude-md.sh --probe <rule-file-path>" >&2
      exit 2
    fi
    unwire_ucm_probe "$2"
    exit $?
  fi
  if [ "${1:-}" = "--extract" ]; then
    if [ "$#" -ne 2 ]; then
      echo "usage: unwire-user-claude-md.sh --extract <rule-file-path>" >&2
      exit 2
    fi
    unwire_ucm_extract "$2"
    exit $?
  fi
  _ucm_usage="usage: unwire-user-claude-md.sh [--file-created yes|no] [--line-end-added yes|no|after-cr] [--only-block <text>] <rule-file-path> [dry_run]"
  _ucm_cli_file_created=""; _ucm_cli_line_end=no; _ucm_cli_only=""
  while [ "$#" -ge 2 ]; do
    case "$1" in
      --file-created) _ucm_cli_file_created="$2" ;;
      --line-end-added) _ucm_cli_line_end="$2" ;;
      --only-block) _ucm_cli_only="$2"; shift 2; continue ;;
      *) break ;;
    esac
    case "$1 $2" in *" yes"|*" no"|"--line-end-added after-cr") ;; *) echo "$_ucm_usage" >&2; exit 2 ;; esac
    shift 2
  done
  if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "$_ucm_usage" >&2
    exit 2
  fi
  unwire_user_claude_md "$1" "${2:-0}" "$_ucm_cli_file_created" "$_ucm_cli_line_end" "$_ucm_cli_only"
fi
