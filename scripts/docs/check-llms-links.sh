#!/usr/bin/env bash
# check-llms-links.sh — the executable half of llms.txt's contract.
#
# llms.txt is the machine-readable router an LLM reads when it is pointed at
# himmel. It ships to the PUBLIC repo, so a relative link that resolves only in
# the private working tree becomes a 404 for every reader who actually uses it.
# Four invariants, all mechanical:
#
#   1. BUDGET   — <= 60 lines and <= 600 words. A router that grows an essay
#                 stops being a router; the word cap is the one that bites (the
#                 current file passed a naive line count while carrying ~600
#                 words about one subsystem).
#   2. FORBIDDEN — no private-repo name, no handovers/ path, no absolute
#                 operator-personal path. These are the leak classes the
#                 pre-commit gate scans for, restated as a doc rule.
#   3. LINKS    — every relative link resolves in the PUBLIC projection: the
#                 path is tracked at HEAD, is not carved out of the public repo
#                 by scripts/lib/public-clone-paths.sh's PRIVATE_PATHS /
#                 DETECTOR_DROP, and does not reach into docs/internals/.
#                 Checking mere on-disk existence would validate against the
#                 private tree and is worthless — precisely the failure that
#                 ships a public llms.txt full of 404s. The internals rule lives
#                 here because it is only decidable after a `../` link has been
#                 resolved against the document's own directory.
#
#   4. NAMED THINGS — every `--flag`, `himmelctl`/`bin.js` verb, slash command,
#                 ENV_VAR and script path llms.txt names exists in the code
#                 (llms.txt only; a renamed flag must not outlive its router).
#
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/grep/sed/wc.
#
# Usage: bash scripts/docs/check-llms-links.sh [<file>]   (default: llms.txt)
# Exit:  0 = all invariants hold, 1 = at least one violation (all are printed).
set -eu

MAX_LINES=60
MAX_WORDS=600

repo_root() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR}/.git" ]; then
    printf '%s\n' "${CLAUDE_PROJECT_DIR}"
    return 0
  fi
  git rev-parse --show-toplevel
}

ROOT=$(repo_root)
TARGET=${1:-llms.txt}
case "$TARGET" in
  /*) FILE="$TARGET" ;;
  *) FILE="$ROOT/$TARGET" ;;
esac

if [ ! -f "$FILE" ]; then
  echo "check-llms-links: no such file: $FILE" >&2
  exit 1
fi

fail=0
report() {
  echo "check-llms-links: FAIL $*" >&2
  fail=1
}

lines=$(wc -l < "$FILE" | tr -d ' ')
words=$(wc -w < "$FILE" | tr -d ' ')
budget="n/a (not llms.txt)"
if [ "$(basename "$FILE")" = "llms.txt" ]; then
  budget="${lines}/${MAX_LINES} lines, ${words}/${MAX_WORDS} words"
  [ "$lines" -le "$MAX_LINES" ] || report "budget: $lines lines exceeds $MAX_LINES"
  [ "$words" -le "$MAX_WORDS" ] || report "budget: $words words exceeds $MAX_WORDS"
fi

forbidden_hit() {
  label=$1
  pattern=$2
  if grep -Eqn "$pattern" "$FILE"; then
    hits=$(grep -Ecn "$pattern" "$FILE" | tr -d ' ')
    report "forbidden ($label): $hits line(s) match /$pattern/"
  fi
}

forbidden_hit "handover state path" '(^|[^A-Za-z0-9_/-])handovers/'
forbidden_hit "absolute home path" '(/home/|/[Uu][Ss][Ee][Rr][Ss]/|[A-Za-z]:\\[Uu][Ss][Ee][Rr][Ss]\\)'

private_repo_name=""
if origin_url=$(git -C "$ROOT" config --get remote.origin.url 2>/dev/null); then
  private_repo_name=$(basename "$origin_url" .git)
fi
public_repo_name=$(basename "${HIMMEL_PUBLIC_REMOTE:-yotamleo/Himmel}" .git)
if [ -n "$private_repo_name" ] &&
   [ "$(printf '%s' "$private_repo_name" | tr '[:upper:]' '[:lower:]')" != \
     "$(printf '%s' "$public_repo_name" | tr '[:upper:]' '[:lower:]')" ] &&
   grep -Fiq -- "$private_repo_name" "$FILE"; then
  hits=$(grep -Fic -- "$private_repo_name" "$FILE" | tr -d ' ')
  report "forbidden (private repo name): $hits line(s) name the private remote's repo"
fi

path_in_token_list() {
  _p=$1
  _list=$2
  for _tok in $_list; do
    case "$_tok" in
      */)
        case "$_p" in "$_tok"*) return 0 ;; esac
        [ "$_p" = "${_tok%/}" ] && return 0
        ;;
      *)
        [ "$_p" = "$_tok" ] && return 0
        case "$_p" in "$_tok"/*) return 0 ;; esac
        ;;
    esac
  done
  return 1
}

PRIVATE_PATHS=""
DETECTOR_DROP=""
carve_source="none (public clone: tracked-ness is the whole test)"
if [ -f "$ROOT/scripts/lib/public-clone-paths.sh" ]; then
  # shellcheck source=/dev/null
  . "$ROOT/scripts/lib/public-clone-paths.sh"
  carve_source="scripts/lib/public-clone-paths.sh"
fi

links=$(grep -o '](\([^)]*\))' "$FILE" | sed 's/^](//; s/)$//' | sort -u)

doc_dir=$(dirname "${FILE#"$ROOT"/}")
[ "$doc_dir" = "." ] && doc_dir=""

ESCAPES_ROOT='!escapes-root'
normalize() {
  printf '%s\n' "$1" | awk -F/ -v esc_marker="$ESCAPES_ROOT" '
    {
      n = 0
      for (i = 1; i <= NF; i++) {
        if ($i == "" || $i == ".") continue
        if ($i == "..") {
          if (n > 0) { n--; continue }
          print esc_marker
          next
        }
        out[++n] = $i
      }
      s = ""
      for (i = 1; i <= n; i++) s = s (i > 1 ? "/" : "") out[i]
      print s
    }'
}

for link in $links; do
  case "$link" in
    http://*|https://*|mailto:*|'#'*) continue ;;
  esac
  path=${link%%#*}
  [ -n "$path" ] || continue
  if [ -n "$doc_dir" ]; then
    path=$(normalize "$doc_dir/$path")
  else
    path=$(normalize "$path")
  fi
  [ -n "$path" ] || continue
  if [ "$path" = "$ESCAPES_ROOT" ]; then
    report "link '$link' traverses above the repository root — it resolves in no clone"
    continue
  fi

  case "$path" in
    docs/internals/*)
      report "forbidden (internal docs link): '$link' resolves into docs/internals/"
      continue
      ;;
  esac

  if path_in_token_list "$path" "$PRIVATE_PATHS"; then
    report "link '$link' targets a PRIVATE_PATHS entry — it does not exist in the public repo"
    continue
  fi
  if path_in_token_list "$path" "$DETECTOR_DROP"; then
    report "link '$link' targets a DETECTOR_DROP path — it is not mirrored publicly"
    continue
  fi
  if [ -z "$(git -C "$ROOT" ls-files -- "$path")" ]; then
    report "link '$link' is not tracked at HEAD — it cannot reach the public clone"
  fi
done

in_code() {
  git -C "$ROOT" grep -qF -- "$1" -- scripts marketplace ':(exclude)scripts/docs/*llms-links.sh'
}

if [ "$(basename "$FILE")" = "llms.txt" ]; then
  while IFS= read -r flag; do
    [ -n "$flag" ] || continue
    in_code "$flag" || report "flag '$flag' appears nowhere in scripts/ or marketplace/"
  done <<EOF
$(grep -oE -- '--[a-z][a-z0-9-]*' "$FILE" | sort -u)
EOF

  while IFS= read -r var; do
    [ -n "$var" ] || continue
    in_code "$var" || report "env var '$var' appears nowhere in scripts/ or marketplace/"
  done <<EOF
$(grep -oE '\b[A-Z][A-Z0-9]*_[A-Z0-9_]+\b' "$FILE" | sort -u)
EOF

  while IFS= read -r verb; do
    [ -n "$verb" ] || continue
    grep -Eq "case '$verb':" "$ROOT/scripts/himmelctl/bin.js" 2>/dev/null ||
      report "himmelctl verb '$verb' has no case in scripts/himmelctl/bin.js"
  done <<EOF
$(grep -oE '(bin\.js|himmelctl) [a-z][a-z-]*' "$FILE" | sed 's/^[^ ]* //' | sort -u)
EOF

  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    name=${cmd##*[/:]}
    plugin=""
    case "$cmd" in *:*) plugin=${cmd#/}; plugin="plugins/${plugin%%:*}/.*" ;; esac
    found=$(git -C "$ROOT" ls-files | grep -E "${plugin}(commands/$name\.md|skills/$name/SKILL\.md)$" || true)
    [ -n "$found" ] || report "slash command '$cmd' has no command or skill file"
  done <<EOF
$(grep -oE '`/[a-z][a-z0-9:-]*' "$FILE" | sed 's/^`//' | sort -u)
EOF

  while IFS= read -r tok; do
    [ -n "$tok" ] || continue
    case "$tok" in *'*'*|'~'*|/*) continue ;; esac
    rel=${tok#himmel/}
    case "$rel" in
      */*) found=$(git -C "$ROOT" ls-files -- "$rel") ;;
      *)
        esc=$(printf '%s' "$rel" | sed 's/\./\\./g')
        found=$(git -C "$ROOT" ls-files | grep -E "(^|/)$esc\$" || true)
        ;;
    esac
    [ -n "$found" ] || report "repo path '$tok' is not tracked at HEAD"
  done <<EOF
$(grep -oE '[A-Za-z0-9_.*~/-]+\.(sh|js|mjs|py|json|yml|yaml)\b' "$FILE" | sort -u)
EOF
fi

if [ "$fail" -eq 0 ]; then
  echo "check-llms-links: OK ${TARGET} — budget ${budget}, carve-outs from ${carve_source}"
fi
exit "$fail"
