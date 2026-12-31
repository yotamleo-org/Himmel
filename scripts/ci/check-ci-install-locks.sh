#!/usr/bin/env bash
# Asserts that every package install the CI runs is locked to artifacts we reviewed.
# Exit: 0 every install locked, 1 violations, 2 no .github/ under the root.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-ci-install-locks.sh: every package install the CI runs is locked to artifacts we reviewed.
Usage: check-ci-install-locks.sh [repo-root]    (default: this checkout)
Checks: pip installs use --require-hashes -r with every entry hashed; npm and bun installs carry
--ignore-scripts (or `install-scripts-ok: <reason>` on that line or the comment above); the claude CLI
comes through pin_fetch, never by package name; the shellcheck-py version equals the pre-commit rev;
every dependabot ecosystem has a cooldown of at least 3 days and pip is listed while requirements files exist.
Exit: 0 all locked, 1 violations (ERROR lines), 2 no .github/ under the root.
EOF
  exit 2 ;;
esac

ROOT="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"
GH="$ROOT/.github"
IMG="$GH/ci-image"
[ -d "$GH" ] || { printf 'ERROR: no .github/ under %s\n' "$ROOT" >&2; exit 2; }

MIN_COOLDOWN_DAYS=3
failures=0
err() { printf 'ERROR: %s\n' "$*"; failures=$((failures + 1)); }

segments() {
  awk '
    function flush(   n, i, parts, seg) {
      if (acc == "") return
      line = acc; sub(/[ \t]#.*$/, "", line)
      n = split(line, parts, /&&|\|\||;|\|/)
      for (i = 1; i <= n; i++) {
        seg = parts[i]; gsub(/^[ \t]+|[ \t]+$/, "", seg)
        if (seg != "") printf "%s\t%d\t%d\t%s\n", FILENAME, start, mark, seg
      }
      acc = ""
    }
    FNR == 1 { flush(); prev = "" }
    {
      raw = $0
      if (acc == "") {
        if (raw ~ /^[ \t]*#/) { prev = raw; next }
        start = FNR
        mark = (raw ~ /install-scripts-ok:/ || prev ~ /install-scripts-ok:/) ? 1 : 0
      } else if (raw ~ /install-scripts-ok:/) mark = 1
      if (raw ~ /\\[ \t]*$/) { sub(/\\[ \t]*$/, "", raw); acc = acc raw " "; next }
      acc = acc raw
      flush()
      prev = $0
    }
    END { flush() }
  ' "$@"
}

resolve_req() {
  local want="$1"
  want="${want%\"}"; want="${want#\"}"
  if [ -f "$ROOT/$want" ]; then printf '%s\n' "$ROOT/$want"
  elif [ -f "$IMG/${want##*/}" ]; then printf '%s\n' "$IMG/${want##*/}"
  fi
}

check_req_file() {
  local f="$1" rel="${1#"$ROOT"/}" out
  out=$(awk '
    { sub(/[ \t]+#.*$/, "") }
    /^[ \t]*$/ || /^[ \t]*#/ { next }
    { if ($0 ~ /\\[ \t]*$/) { sub(/\\[ \t]*$/, ""); acc = acc $0 " "; next }
      line = acc $0; acc = ""
      if (line ~ /^[ \t]*-/) next
      n++
      if (!match(line, /--hash=sha256:[0-9a-f]+/) || RLENGTH != 78) printf "entry without a sha256 hash: %s\n", line
    }
    END { if (n == 0) print "no requirements listed" }
  ' "$f")
  [ -n "$out" ] && while IFS= read -r l; do err "$rel: $l"; done <<< "$out"
}

files=()
for f in "$GH"/workflows/*.yml "$GH"/workflows/*.yaml "$IMG/Dockerfile"; do
  [ -f "$f" ] && files+=("$f")
done

if [ "${#files[@]}" -gt 0 ]; then
  recs=$(segments "${files[@]}")
else
  recs=""
fi

checked_reqs=""
pip_re='(^|[^[:alnum:]_.-])pip3?[[:space:]]+install([[:space:]]|$)'
npm_re='(^|[^[:alnum:]_.-])(npm[[:space:]]+(ci|install)|bun[[:space:]]+install)([[:space:]]|$)'
claude_re='((npm|bun)[[:space:]]+(i|install|add)|npx|bunx)[[:space:]].*@anthropic-ai/claude-code'
claude_dl_re='claude-code-releases'
claude_pipe_re='claude\.ai/install'
# shellcheck disable=SC2016
claude_pin_re='^pin_fetch[[:space:]]+"[^"]*claude-code-releases/\$\{CLAUDE_VERSION\}/[^"]*"[[:space:]]+"\$CLAUDE_LINUX_X64_SHA256"[[:space:]]+("\$RUNNER_TEMP/[A-Za-z0-9_.-]+")[[:space:]]*$'
claude_verified=0
pend_dest=""; pend_rel=""; pend_file=""
installs_verified() {
  local -a tok pos=()
  local i=0 n mode_re name_re target_re
  target_re='^/[A-Za-z0-9_./-]+$'
  mode_re='^([0-7]{3,4}|[ugoa]*[-+=][rwxXst]+(,[ugoa]*[-+=][rwxXst]+)*)$'
  name_re='^[A-Za-z0-9_][A-Za-z0-9_.-]*$'
  read -ra tok <<< "$1"
  [ "${tok[0]:-}" = sudo ] && i=1
  [ "${tok[$i]:-}" = install ] || return 1
  i=$((i + 1)); n=${#tok[@]}
  while [ "$i" -lt "$n" ] && [[ "${tok[$i]}" == -* ]]; do
    case "${tok[$i]}" in
      --) i=$((i + 1)); break ;;
      -D|-v) ;;
      --mode=*) [[ "${tok[$i]#--mode=}" =~ $mode_re ]] || return 1 ;;
      -m?*) [[ "${tok[$i]#-m}" =~ $mode_re ]] || return 1 ;;
      -m) i=$((i + 1)); [[ "${tok[$i]:-}" =~ $mode_re ]] || return 1 ;;
      -o|-g) i=$((i + 1)); [[ "${tok[$i]:-}" =~ $name_re ]] || return 1 ;;
      *) return 1 ;;
    esac
    i=$((i + 1))
  done
  while [ "$i" -lt "$n" ]; do
    pos+=("${tok[$i]}")
    i=$((i + 1))
  done
  [ "${#pos[@]}" -eq 2 ] && [ "${pos[0]}" = "$2" ] && [[ "${pos[1]}" =~ $target_re ]]
}
while IFS=$'\t' read -r file line mark seg; do
  [ -n "$seg" ] || continue
  rel="${file#"$ROOT"/}:$line"
  if [ -n "$pend_dest" ]; then
    if [ "$file" != "$pend_file" ] || ! installs_verified "$seg" "$pend_dest"; then
      err "$rel: the command after pin_fetch installs a different file than pin_fetch verified ($pend_dest, fetched at $pend_rel): $seg"
    fi
    pend_dest=""
  fi
  if [[ "$seg" =~ $pip_re ]]; then
    if [[ "$seg" != *--require-hashes* ]]; then
      err "$rel: pip install without --require-hashes: $seg"
    fi
    reqs=()
    rest="$seg"
    while [[ "$rest" =~ (^|[[:space:]])(-r|--requirement)(=|[[:space:]]+)([^[:space:]]+)(.*)$ ]]; do
      reqs+=("${BASH_REMATCH[4]}")
      rest="${BASH_REMATCH[5]}"
    done
    if [ "${#reqs[@]}" -eq 0 ]; then
      err "$rel: pip install names no hashed requirements file (-r <file>): $seg"
    fi
    for req in "${reqs[@]+"${reqs[@]}"}"; do
      path=$(resolve_req "$req")
      if [ -z "$path" ]; then
        err "$rel: requirements file not found: $req"
      else
        case " $checked_reqs " in *" $path "*) ;; *) checked_reqs="$checked_reqs $path"; check_req_file "$path" ;; esac
      fi
    done
  fi
  if [[ "$seg" =~ $claude_re ]]; then
    err "$rel: claude-code installed by name; install the native binary through pin_fetch (installer-pins.sh): $seg"
  elif [[ "$seg" =~ $npm_re ]] && [[ "$seg" != *--ignore-scripts* ]] && [ "$mark" != 1 ]; then
    err "$rel: install scripts enabled (add --ignore-scripts, or an install-scripts-ok: <reason> comment): $seg"
  fi
  if [[ "$seg" =~ $claude_pipe_re ]]; then
    err "$rel: claude installed from the unpinned claude.ai installer; use pin_fetch with the pinned sha256: $seg"
  elif [[ "$seg" =~ $claude_dl_re ]]; then
    if [[ "$seg" =~ $claude_pin_re ]]; then
      [ "$file" = "$GH/workflows/ci.yml" ] && claude_verified=1
      pend_dest="${BASH_REMATCH[1]}"; pend_rel="$rel"; pend_file="$file"
    else
      err "$rel: native claude binary downloaded without a sha256-verified pin_fetch: $seg"
    fi
  fi
done <<< "$recs"
[ -z "$pend_dest" ] || err "$pend_rel: nothing installs the file pin_fetch verified ($pend_dest)"

cli_pin=$(sed -n "s/^ *CLAUDE_CLI_VERSION: '\([0-9][0-9.]*\)'.*/\1/p" "$GH/workflows/ci.yml" | sed -n 1p)
pins="$ROOT/scripts/machine-setup/installer-pins.sh"
if [ -n "$cli_pin" ]; then
  if [ ! -f "$pins" ]; then
    err "scripts/machine-setup/installer-pins.sh missing (the claude CLI would install unpinned)"
  else
    pin_ver=$(sed -n 's/^CLAUDE_VERSION="\([0-9][0-9.]*\)".*/\1/p' "$pins" | sed -n 1p)
    pin_sha=$(sed -n 's/^CLAUDE_LINUX_X64_SHA256="\([0-9a-f]*\)".*/\1/p' "$pins" | sed -n 1p)
    [ "$pin_ver" = "$cli_pin" ] || err "scripts/machine-setup/installer-pins.sh pins claude '${pin_ver:-none}' but ci.yml CLAUDE_CLI_VERSION is '$cli_pin' (bump both)"
    [ "${#pin_sha}" -eq 64 ] || err "scripts/machine-setup/installer-pins.sh: CLAUDE_LINUX_X64_SHA256 is not a 64-hex sha256"
  fi
  [ "$claude_verified" = 1 ] || err ".github/workflows/ci.yml: the claude CLI is not installed through a sha256-verified pin_fetch of the claude-code-releases binary"
fi

req_sc="$IMG/requirements-shellcheck.txt"
if [ -f "$req_sc" ]; then
  want=$(awk '/repo:.*shellcheck-py/ {f=1; next} f && /rev:/ {sub(/^.*rev:[ ]*v?/, ""); print; exit}' "$ROOT/.pre-commit-config.yaml")
  have=$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "$req_sc" | sed -n 1p)
  [ -n "$want" ] && [ "$want" = "$have" ] || err ".github/ci-image/requirements-shellcheck.txt pins shellcheck-py '${have:-none}' but .pre-commit-config.yaml pins '${want:-none}'"
fi

dep="$GH/dependabot.yml"
if [ -f "$dep" ]; then
  out=$(awk -v min="$MIN_COOLDOWN_DAYS" '
    function close_block() {
      if (eco == "") return
      if (days == "") printf "dependabot %s: no cooldown.default-days\n", eco
      else if (days + 0 < min) printf "dependabot %s: cooldown %s days is below %d\n", eco, days, min
      if (eco == "pip") pip = 1
    }
    /^[ \t]*-[ \t]*package-ecosystem:/ {
      close_block(); eco = $0; sub(/^.*package-ecosystem:[ \t]*/, "", eco); gsub(/["\047 \t]/, "", eco); days = ""; next
    }
    /^[ \t]+default-days:/ && eco != "" { d = $0; sub(/^.*default-days:[ \t]*/, "", d); sub(/[ \t#].*$/, "", d); days = d }
    END { close_block(); if (!pip) print "dependabot: no pip ecosystem entry" }
  ' "$dep")
  if [ -n "$out" ]; then
    while IFS= read -r l; do
      case "$l" in
        "dependabot: no pip ecosystem entry")
          ls "$IMG"/requirements*.txt >/dev/null 2>&1 && err ".github/dependabot.yml: no pip ecosystem entry for the requirements files in .github/ci-image/" ;;
        *) err ".github/dependabot.yml: ${l#dependabot }" ;;
      esac
    done <<< "$out"
  fi
fi

if [ "$failures" -gt 0 ]; then
  printf '%d install-lock violation(s). See scripts/ci/check-ci-install-locks.sh for the rules.\n' "$failures"
  exit 1
fi
exit 0
