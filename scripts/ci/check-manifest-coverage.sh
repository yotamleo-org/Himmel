#!/usr/bin/env bash
# Asserts Dependabot watches every tracked manifest and each watched directory has a release-age buffer.
# Exit: 0 covered and buffered, 1 violations, 2 the scan itself failed.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-manifest-coverage.sh: Dependabot watches every dependency manifest, and each watched directory
with a bun or npm lockfile, and each pip one, has a release-age buffer of at least 3 days.
Usage: check-manifest-coverage.sh [repo-root]    (default: this checkout)
Buffers: bunfig.toml minimumReleaseAge (bun), .npmrc min-release-age (npm), uv.toml exclude-newer (pip).
Every dependabot updates entry sets labels: []. Exempt prefixes are listed in the script.
Exit: 0 covered and buffered, 1 violations (ERROR lines), 2 no .github/dependabot.yml under the root
or its files cannot be listed.
EOF
  exit 2 ;;
esac

ROOT="$(cd "${1:-$(dirname "$0")/../..}" 2>/dev/null && pwd -P)" # swallow-ok: a missing root falls through to the dependabot.yml error below
DEP="$ROOT/.github/dependabot.yml"
[ -f "$DEP" ] || { printf 'ERROR: no .github/dependabot.yml under %s\n' "$ROOT" >&2; exit 2; }

MIN_DAYS=3
MIN_SECONDS=$((MIN_DAYS * 86400))

EXEMPT=(
  "marketplace/plugins/claude-hud|vendored tree, moves on a re-vendor (its VENDORED.md)"
  "marketplace/plugins/pstack/skills/statechart/scripts|pinned upstream vendor, moves only on re-vendor (pstack/VENDORED.md)"
  "scripts/lanes/bench/fixtures|benchmark fixtures, never installed"
)

failures=0
err() { printf 'ERROR: %s\n' "$*"; failures=$((failures + 1)); }

unlabeled=$(sed 's/^[[:space:]]*#.*$//' "$DEP" | awk '
  function flush() { if (n && !ok) print n "\t" eco }
  /^  - package-ecosystem:/ { flush(); n++; ok = 0; eco = $0; sub(/.*package-ecosystem:[ \t]*/, "", eco); gsub(/["\047 \t]/, "", eco); next }
  /^    labels:[ \t]*\[\][ \t]*(#.*)?$/ { ok = 1 }
  END { flush() }
')
while IFS=$'\t' read -r n eco; do
  [ -n "$n" ] || continue
  err ".github/dependabot.yml: updates entry $n ($eco) must set labels: []"
done <<< "$unlabeled"

watched=$(sed 's/^[[:space:]]*#.*$//' "$DEP" | awk '
  function clean(s) { sub(/[ \t]+#.*$/, "", s); gsub(/["\047 \t]/, "", s); return s }
  /^[ \t]*-[ \t]*package-ecosystem:/ { eco = $0; sub(/.*package-ecosystem:/, "", eco); eco = clean(eco); indirs = 0; next }
  /^[ \t]*directories:/ { indirs = 1; next }
  /^[ \t]*directory:/ { d = $0; sub(/.*directory:/, "", d); print eco "\t" clean(d); indirs = 0; next }
  indirs && /^[ \t]*-[ \t]*["\047]?\// { d = $0; sub(/^[ \t]*-[ \t]*/, "", d); print eco "\t" clean(d); next }
  indirs && !/^[ \t]*$/ { indirs = 0 }
')

if [ "$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null)" = "$ROOT" ]; then # swallow-ok: not a git root means fall back to find
  files=$(git -C "$ROOT" ls-files) || { echo "manifest-coverage: git ls-files failed in $ROOT" >&2; exit 2; }
else
  files=$(cd "$ROOT" && find . -type f -not -path '*/node_modules/*' -not -path './.git/*' | sed 's|^\./||') || { echo "manifest-coverage: file discovery failed in $ROOT" >&2; exit 2; }
fi

exempt_reason() {
  local e
  for e in "${EXEMPT[@]}"; do
    case "$1" in "${e%%|*}"/*) printf '%s\n' "${e#*|}"; return 0 ;; esac
  done
  return 1
}

has_file() { grep -qxF -- "$1" <<< "$files"; }

check_buffer() {
  local eco="$1" dir="$2" pre="${2:+$2/}" f v
  case "$eco" in
    npm|bun)
      if has_file "${pre}bun.lock" || has_file "${pre}bun.lockb"; then
        f="$ROOT/${pre}bunfig.toml"
        v=$(awk '/^\[/ { sec = $0 } sec == "[install]" && /^[ \t]*minimumReleaseAge[ \t]*=/ { sub(/^[^=]*=[ \t]*/, ""); sub(/[ \t#].*$/, ""); print; exit }' "$f" 2>/dev/null) # swallow-ok: a missing bunfig.toml reads empty and is reported as missing
        if [ -z "$v" ]; then err "${pre}bunfig.toml: no [install] minimumReleaseAge (bun lockfile present)"
        elif ! [[ "$v" =~ ^[0-9]+$ ]] || [ "$v" -lt "$MIN_SECONDS" ]; then err "${pre}bunfig.toml: minimumReleaseAge $v is below $MIN_SECONDS (3 days)"; fi
      fi
      if has_file "${pre}package-lock.json"; then
        f="$ROOT/${pre}.npmrc"
        v=$(sed -n 's/^[[:space:]]*min-release-age[[:space:]]*=[[:space:]]*\([0-9]*\)[[:space:]]*$/\1/p' "$f" 2>/dev/null | head -1) # swallow-ok: a missing .npmrc reads empty and is reported as missing
        if [ -z "$v" ]; then err "${pre}.npmrc: no min-release-age (package-lock.json present)"
        elif [ "$v" -lt "$MIN_DAYS" ]; then err "${pre}.npmrc: min-release-age $v is below $MIN_DAYS days"; fi
      fi ;;
    pip)
      f="$ROOT/${pre}uv.toml"
      v=$(sed -n 's/^[[:space:]]*exclude-newer[[:space:]]*=[[:space:]]*"\([0-9]*\) days"[[:space:]]*$/\1/p' "$f" 2>/dev/null | head -1) # swallow-ok: a missing uv.toml reads empty and is reported as missing
      if [ -z "$v" ]; then err "${pre}uv.toml: no exclude-newer = \"N days\" (pip requirements present)"
      elif [ "$v" -lt "$MIN_DAYS" ]; then err "${pre}uv.toml: exclude-newer $v days is below $MIN_DAYS"; fi ;;
  esac
}

while IFS= read -r dir; do
  [ -n "$dir" ] || continue
  if has_file "${dir#/}/bun.lock" && ! has_file "${dir#/}/package-lock.json"; then
    err ".github/dependabot.yml: $dir has a bun.lock and stands under npm; that stops the npm job for every folder (move it to the bun entry)"
  fi
done <<< "$(awk -F'\t' '$1 == "npm" { print $2 }' <<< "$watched")"

HOLDS="$ROOT/scripts/upstreams/pin-holds.json"
ignored=$(awk '/^[[:space:]]*-[[:space:]]*dependency-name:/ { sub(/^[^:]*:[[:space:]]*/, ""); print }' "$DEP")
while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    *'# hold: '?*)
      key="${line#*# hold: }"
      jq -e --arg k "$key" 'any(.holds[]; .key == $k)' "$HOLDS" > /dev/null ||
        err ".github/dependabot.yml: ${line%% *} is left out for the hold '$key', which is not in scripts/upstreams/pin-holds.json (take the line out, or name the row)" ;;
    *'# kept out: '?*) ;;
    *) err ".github/dependabot.yml: ${line%% *} is left out without '# hold: <key>' or '# kept out: <reason>'" ;;
  esac
done <<< "$ignored"

manifests=0 exempt=0
buffered=""
while IFS= read -r path; do
  [ -n "$path" ] || continue
  case "${path##*/}" in
    package.json)
      eco=npm dir="${path%package.json}"
      if has_file "${dir}bun.lock" && ! has_file "${dir}package-lock.json"; then eco=bun; fi ;;
    go.mod) eco=gomod ;;
    requirements*.txt) eco=pip ;;
    Dockerfile) eco=docker ;;
    *) continue ;;
  esac
  manifests=$((manifests + 1))
  if exempt_reason "$path" >/dev/null; then exempt=$((exempt + 1)); continue; fi
  dir="${path%/*}"; [ "$dir" = "$path" ] && dir=""
  if ! grep -qxF -- "$eco	/$dir" <<< "$watched"; then
    err "$path: no $eco entry for /$dir in .github/dependabot.yml (add one, or exempt it in check-manifest-coverage.sh with a reason)"
    continue
  fi
  case " $buffered " in *" $eco:$dir "*) ;; *) buffered="$buffered $eco:$dir"; check_buffer "$eco" "$dir" ;; esac
done <<< "$files"

printf 'manifest-coverage: %d manifest(s), %d exempt, %d violation(s)\n' "$manifests" "$exempt" "$failures"
[ "$failures" -eq 0 ]
