#!/usr/bin/env bash
set -uo pipefail

usage() {
  cat <<'EOF'
unwire-hermes-guard.sh - remove what an older Himmel put into a user's Hermes home, and nothing else.

Usage: unwire-hermes-guard.sh <hermes home> [dry_run]

Ours, as the former installer wrote it:
  - the entry in config.yaml and profiles/*/config.yaml that runs this home's own
    agent-hooks/parity_guard.py before each tool call, unless that file is there
    and is a link or not a version Himmel shipped, and the entry with both
    session-end hooks of one Himmel checkout in the himmel_agent profile, each
    while every value in it is the one the installer wrote (the path to Python or
    Node differs from machine to machine, so any is taken)
  - agent-hooks/parity_guard.py, while it is byte for byte a version Himmel shipped
  - profiles/himmel_agent/SOUL.md, while it is byte for byte a text Himmel shipped

Everything else stays: Hermes itself, its service, chats, keys, other hooks,
every profile folder, edited files and entries, and anything behind a link. The
guard file stays too while a config still names it or Hermes may be running,
because Hermes refuses every tool call when a hook it must run is missing.
A config stays as it is when its hooks block is not "event:" lines with
"- key: value" entries under them.
Exit 1 when a file of ours could not be changed.
EOF
}

GUARD_REL="agent-hooks/parity_guard.py"
GUARD_SHIPPED='549cb25f70c78078115fd047940d9f9696c04c67b9cf1ce00be18ba388e4dbdc
96063f2e7c04f3e0910fb6f88115f33d81e61c50733267fe3fa3df5e67d829d8
269ed2df05664bc8804cf8504405ddcaf3ec572237b23b1682336b877d9ce81e
a9b41d7c6ecb72cfbc4e0d73b03019f5743092863305b842534783617042f42c
29322485167789cf663eaaaf360087885c75238630d631678c4625e31ae5bfc6
e760383789cb1e1fe539f64a47b8052006100bb3661ebc0631fc0ac4c35c357a
85f1c4d583359f48ea64f7e702fb2364f4db32c23f7e93d6bc869f020a9a8c26
6c68b7c776070f52f0f3f6263fac1485e06ebb5d677af11f7d585859e870aec0
bda9a1b7386d414a990e96274bc4f2884bc1f0caabd64abddba3af5c89190a9c
b97d2e00b3138a2ba862401c46df94f850f76c21c4520c87ab36de1060acb6d1
e7afb7c023f00c7ff0b2a896554f3e13645070b9a8abdb02b3e0f4c95b64d93f
978ea3e1cedad6c79276a4f0f0fda374e128b3bae06cf43d107ba7755cdfbb14
fea03280fde980c73aa5fc8b897a19e95339138ef939f47c0d7dcd917d400d91
5fa674972dcf8475bf140a98d8431f98d3da3c88c14376b590b84f0009d6c474
e41278cdeae40cbc7edd9dc2d28fd4f6365e4d3abc5aa88e58ef52458412ff5c
9b694b402e61951ca4c1b73726b2651ca11e9d8ed47c8d2f9125efd5106da986
418e5e993a560c132bfc52abbf8ba9c30395863c295c6fd77b342aa4658a3a9e
e34809aa2aeb1cc025ad96c17bb792620658296f72009eec038ea5fe6012c7bd
2759b6809533081b357a0ea65cec7579395ea7a78e56842a21e148b3810560b9
41e0066146a6e324ba24d3e3db81fee11a69bd239c9e5aac38a7270afeed8d2f
b0cb5810a247d8e6ab35948b1d08b38e577e48161f86a6c7bc337208ef696815
7a492fe129fc847edb5430388453b4470e3dba6c5ce5b481526469f0cd4ef8d2
88470e70ea53250ab8fd449bca4055fb3c05721903e05ce1dbb7e28b042bf10f
512992e4e5a48ec2a816934afd4c7a999bc3736c26ad41253a4bc67e33c90fc6
3d0cba58d61a79974524fb9a9d4826ea0d9c1cae6975ca15bb4b643aa9a0bbf3
6e03dc7a44c81355398e2ec4f067a9295383e8fc52e38808d143876aaeefc3ce
3ac3ecc6f9573b60f6e5dea7b41b32d128811ac4b12a6d2b8c2020a8a6973b42
5f97cc86ba715c07afeb5f9857347a06cb264a15bb5c2efa5257ce0cca5d946c
c0ae239ac10c8f372554f062e26c50aecb6573f320b9e874f57a07639a3af7cc
b27b89a0a5cb9904902463405f53da8f1434c138c655d719ce408cee179eb54c
52d4586bbbaec568879683570fcc1b2f0ba1bfefc328d181ecba66df8a1084b5
3399928236708d3a01b6a4a123b99532c8adc2de34fae9d03b00b0c30185eda6
fdb39e55649ec2c8ef7e0d800d4b3bd7851ca40586e92c85299a1efc4ad280d3
f2adb5039ad625cde09bd4865fd9b80f1fa477569bc176dd825d86f5a641a6e7'
SOUL_SHIPPED='022d8b0876aa2a4b5f7666a5667229765c438d734546e3b4460a845b7596ad1b
cb1f9c4e2d0f50e79cafaeef688484ac3552e7b461f4e451e9f185e2b8986c82
e04c927e65ad1ed5e28deafe46e65a710321d4bd5e17ca750f130278fdb79d75'

sha_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -c1-64
}

shipped() { grep -qxF "$(sha_of "$1")" <<< "$2"; }

our_file() { [ -f "$1" ] && [ ! -L "$1" ] && [ ! -L "${1%/*}" ] && shipped "$1" "$2"; }

hermes_runs() {
  command -v pgrep >/dev/null 2>&1 || return 0
  pgrep -u "$(id -u)" -f '(^|[/[:space:]])hermes([[:space:]]|$)|hermes_cli|/hermes-agent/' >/dev/null 2>&1
  [ "$?" -ne 1 ]
}

without_our_hooks() {
  GUARD="$2" AGENT="$3" LAST_LINE_ENDS="$(tail -c 1 "$1" | wc -l)" awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    function blank(s) { return s ~ /^[ \t]*(#.*)?\r?$/ }
    function plain(v,   q) {
      q = substr(v, 1, 1)
      if (length(v) < 2 || substr(v, length(v)) != q) return ""
      v = substr(v, 2, length(v) - 2)
      if (q == "\047") gsub(/\047\047/, "\047", v)
      else if (q == "\"") { gsub(/\\"/, "\"", v); if (v ~ /\\/) return "" }
      else return ""
      return v
    }
    function bare(v) { return v ~ /^["\047]/ ? plain(v) : v }
    function ours(first, last, at, name,   k, t, key, val, cmd, n, part, hooks) {
      for (k = first; k <= last; k++) {
        t = line[k]; sub(/\r$/, "", t)
        if (t ~ /^[ \t]*$/) continue
        if (t ~ /^[ \t]*#/) return 0
        if (k == first) { sub(/^ *- +/, "", t) }
        else if (indent(t) > at) { sub(/^ +/, "", t); if (key == "") return 0; val[key] = val[key] " " t; continue }
        else if (indent(t) < at) return 0
        else sub(/^ +/, "", t)
        if (t !~ /^(matcher|command|timeout|fail_closed):( |$)/) return 0
        key = t; sub(/:.*/, "", key)
        if (key in val) return 0
        sub(/^[a-z_]+: */, "", t); val[key] = t
      }
      cmd = plain(val["command"])
      n = split(cmd, part, "\"")
      if (n < 5 || part[1] != "" || part[n] != "") return 0
      if (name == "pre_tool_call")
        return n == 5 && part[2] ~ /(^|[\/\\])python[0-9.]*(\.exe)?$/ && part[3] == " " && part[4] != "" && part[4] == ENVIRON["GUARD"] && val["timeout"] == "10" \
          && (!("fail_closed" in val) || val["fail_closed"] == "true") \
          && (bare(val["matcher"]) == ".*" || bare(val["matcher"]) == "write_file|patch|read_file|search_files|terminal|delete_file|remove_file|move_file|rename_file|mcp__.*")
      if (name != "on_session_finalize" || ENVIRON["AGENT"] != 1 || val["timeout"] != "20" || ("matcher" in val) || ("fail_closed" in val)) return 0
      if (part[2] !~ /(^|[\/\\])node(\.exe)?$/) return 0
      hooks = part[4]
      if (!sub(/\/scripts\/hooks\/run-hook-with-bash\.js$/, "/scripts/hooks/", hooks)) return 0
      return cmd == "\"" part[2] "\" \"" part[4] "\" --chain --lifecycle \"" hooks "refresh-where-are-we-on-end.sh\" \"" hooks "telegram-session-end.sh\""
    }
    { line[NR] = $0 }
    END {
      level = -1
      for (i = 1; i <= NR && !odd; i++) {
        if (blank(line[i])) continue
        item = line[i] ~ /^ *-([ \t]|\r?$)/
        if (indent(line[i]) == 0 && !item) {
          hooks = 0; event = 0
          if (line[i] ~ /^hooks:[ \t]*(#.*)?\r?$/) { if (seen++) odd = 1; hooks = i }
          continue
        }
        if (!hooks) continue
        if (line[i] ~ /^ *\t/) { odd = 1; continue }
        if (!item) {
          if (level < 0) level = indent(line[i])
          if (indent(line[i]) != level) { odd = 1; continue }
          kids++
          event = line[i] ~ /^ *[A-Za-z_]+:[ \t]*(#.*)?\r?$/ ? i : 0
          continue
        }
        if (!event || indent(line[i]) < level) { odd = 1; continue }
        at = indent(line[i]); last = i
        for (j = i + 1; j <= NR; j++) {
          if (blank(line[j])) continue
          if (indent(line[j]) <= at) break
          last = j
        }
        entries[event]++
        t = line[i]; match(t, /^ *- */)
        width = RLENGTH
        name = line[event]; gsub(/^ *|:.*$/, "", name)
        if (ours(i, last, width, name)) { for (k = i; k <= last; k++) drop[k] = 1; gone[event]++ }
        i = last
        block[event] = hooks
      }
      for (e in gone) if (gone[e] == entries[e]) { drop[e] = 1; lost++; h = block[e] }
      if (lost && lost == kids) drop[h] = 1
      if (odd) exit 9
      for (i = 1; i <= NR; i++) if (!(i in drop)) { printf "%s%s", line[i], (i < NR || ENVIRON["LAST_LINE_ENDS"] + 0 ? "\n" : ""); kept++ }
      if (kept == NR) exit 9
    }' "$1"
}

unwire_hermes_guard() {
  local home="${1%/}" dry="${2:-0}" cfg tmp left rc=0 named=0 did=0 guard own soul linked agent out
  [ -d "$home" ] || return 0
  guard="$home/$GUARD_REL"
  if [ -L "$home" ]; then
    [ ! -f "$guard" ] || echo "  kept what himmel put into $home: that folder is a link"
    return 0
  fi
  own="$guard"
  if [ -e "$guard" ] || [ -L "$guard" ] || [ -L "${guard%/*}" ]; then
    our_file "$guard" "$GUARD_SHIPPED" || own=""
  fi
  for cfg in "$home/config.yaml" "$home"/profiles/*/config.yaml; do
    [ -f "$cfg" ] || continue
    left="$cfg" tmp="" linked=0 agent=0
    [ "$cfg" != "$home/profiles/himmel_agent/config.yaml" ] || agent=1
    if [ -L "$cfg" ] || { [ "$cfg" != "$home/config.yaml" ] && { [ -L "$home/profiles" ] || [ -L "${cfg%/*}" ]; }; }; then linked=1; fi
    if [ "$linked" = 0 ] && grep -qF -e parity_guard.py -e /refresh-where-are-we-on-end.sh "$cfg"; then
      out=0
      if tmp="$(mktemp "$cfg.himmel.XXXXXX")" && cp -p "$cfg" "$tmp"; then
        without_our_hooks "$cfg" "$own" "$agent" > "$tmp" || out=$?
        [ "$out" -ne 9 ] || { rm -f -- "$tmp"; tmp=""; }
      else
        out=1
      fi
      if [ "$out" -ne 0 ] && [ "$out" -ne 9 ]; then
        echo "  ERROR: could not work on $cfg" >&2
        [ -z "$tmp" ] || rm -f -- "$tmp"
        rc=1
        named=1
        continue
      fi
      left="${tmp:-$cfg}"
    fi
    ! grep -qF parity_guard.py "$left" || named=1
    [ -n "$tmp" ] || continue
    if [ "$dry" = 1 ]; then
      rm -f -- "$tmp"
      echo "DRY: would remove himmel's hook entries from $cfg"
    elif mv -- "$tmp" "$cfg"; then
      echo "  removed himmel's hook entries from $cfg"
      did=1
    else
      rm -f -- "$tmp"
      echo "  ERROR: could not write $cfg" >&2
      rc=1
      named=1
    fi
  done
  if our_file "$guard" "$GUARD_SHIPPED"; then
    if [ "$named" = 1 ]; then
      echo "  kept $guard: a Hermes config still names it"
    elif hermes_runs; then
      echo "  kept $guard: Hermes may be running and would refuse every tool call without it. Restart Hermes, then delete this file."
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
  if [ ! -L "$home/profiles" ] && our_file "$soul" "$SOUL_SHIPPED"; then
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
    echo "  Hermes itself is kept, with its profiles, chats and keys."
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
