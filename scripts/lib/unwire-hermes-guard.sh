#!/usr/bin/env bash
set -uo pipefail

usage() {
  cat <<'EOF'
unwire-hermes-guard.sh - remove what an older Himmel put into a user's Hermes home, and nothing else.

Usage: unwire-hermes-guard.sh <hermes home> [dry_run]

Ours, as the former installer wrote it:
  - the hook entries in config.yaml and profiles/*/config.yaml that run
    agent-hooks/parity_guard.py or Himmel's own session-end hooks
  - agent-hooks/parity_guard.py
  - profiles/himmel_agent/SOUL.md, while it is still the text Himmel shipped

Hermes itself, its service, chats, keys, other hooks and every profile folder
stay. The guard file stays too while a config still names it, because Hermes
refuses every tool call when a hook it must run is missing.
Exit 1 when a file of ours could not be changed.
EOF
}

GUARD_REL=agent-hooks/parity_guard.py
GUARD_TITLE='parity_guard.py — Hermes pre_tool_call guard'
SOUL_SHIPPED='022d8b0876aa2a4b5f7666a5667229765c438d734546e3b4460a845b7596ad1b
cb1f9c4e2d0f50e79cafaeef688484ac3552e7b461f4e451e9f185e2b8986c82
e04c927e65ad1ed5e28deafe46e65a710321d4bd5e17ca750f130278fdb79d75'

sha_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -c1-64
}

without_our_hooks() {
  awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    function blank(s) { return s ~ /^[ \t]*(#.*)?\r?$/ }
    { line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        if (blank(line[i])) continue
        if (indent(line[i]) == 0 && line[i] !~ /^- /) { hooks = (line[i] ~ /^hooks:[ \t]*(#.*)?\r?$/) ? i : 0; event = 0; continue }
        if (!hooks) continue
        if (line[i] !~ /^ *- /) { event = i; parent[i] = hooks; isevent[i] = 1; kids[hooks]++; continue }
        at = indent(line[i]); last = i; text = line[i]
        for (j = i + 1; j <= NR; j++) {
          if (blank(line[j])) continue
          if (indent(line[j]) <= at) break
          last = j; text = text "\n" line[j]
        }
        if (event) entries[event]++
        if (index(text, "/agent-hooks/parity_guard.py") || (index(text, "/run-hook-with-bash.js") && index(text, "/refresh-where-are-we-on-end.sh"))) {
          for (k = i; k <= last; k++) drop[k] = 1
          if (event) gone[event]++
        }
        i = last
      }
      for (e in isevent) if (gone[e] && gone[e] == entries[e]) { drop[e] = 1; lost[parent[e]]++ }
      for (h in lost) if (lost[h] == kids[h]) drop[h] = 1
      for (i = 1; i <= NR; i++) if (!(i in drop)) print line[i]
    }' "$1"
}

unwire_hermes_guard() {
  local home="${1%/}" dry="${2:-0}" cfg tmp rc=0 named=0 did=0 guard soul
  [ -d "$home" ] || return 0
  guard="$home/$GUARD_REL"
  for cfg in "$home/config.yaml" "$home"/profiles/*/config.yaml; do
    [ -f "$cfg" ] || continue
    if [ ! -L "$cfg" ] && grep -qF -e "/$GUARD_REL" -e /refresh-where-are-we-on-end.sh "$cfg"; then
      if ! tmp="$(mktemp "$cfg.himmel.XXXXXX")" || ! cp -p "$cfg" "$tmp" || ! without_our_hooks "$cfg" > "$tmp"; then
        echo "  ERROR: could not work on $cfg" >&2
        [ -z "$tmp" ] || rm -f -- "$tmp"
        rc=1
        named=1
        continue
      fi
      if cmp -s "$cfg" "$tmp"; then
        rm -f -- "$tmp"
      elif [ "$dry" = 1 ]; then
        rm -f -- "$tmp"
        echo "DRY: would remove himmel's hook entries from $cfg"
        continue
      elif mv -- "$tmp" "$cfg"; then
        echo "  removed himmel's hook entries from $cfg"
        did=1
      else
        rm -f -- "$tmp"
        echo "  ERROR: could not write $cfg" >&2
        rc=1
      fi
    fi
    ! grep -qF "/$GUARD_REL" "$cfg" || named=1
  done
  if [ -f "$guard" ] && [ ! -L "$guard" ] && head -n 3 "$guard" | grep -qF "$GUARD_TITLE"; then
    if [ "$named" = 1 ]; then
      echo "  kept $guard: a Hermes config still runs it"
    elif [ "$dry" = 1 ]; then
      echo "DRY: would remove $guard"
    elif rm -f -- "$guard"; then
      echo "  removed $guard"
      did=1
      rmdir -- "${guard%/*}" 2>/dev/null || true
    else
      echo "  ERROR: could not remove $guard" >&2
      rc=1
    fi
  fi
  soul="$home/profiles/himmel_agent/SOUL.md"
  if [ -f "$soul" ] && [ ! -L "$soul" ] && grep -qxF "$(sha_of "$soul")" <<< "$SOUL_SHIPPED"; then
    if [ "$dry" = 1 ]; then
      echo "DRY: would remove $soul"
    elif rm -f -- "$soul"; then
      echo "  removed $soul"
      did=1
    else
      echo "  ERROR: could not remove $soul" >&2
      rc=1
    fi
  fi
  if [ "$did" = 1 ]; then
    echo "  Hermes itself is kept, with its profiles, chats and keys. If it is running, restart it so that it stops asking for the removed hook."
  fi
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    "") usage >&2; exit 2 ;;
  esac
  unwire_hermes_guard "$@"
fi
