#!/usr/bin/env bash
# minerva-trace-lint.sh - checks spec and plan before the hand-off to execution.
set -u
set -f

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
minerva-trace-lint.sh - checks spec and plan before the hand-off to execution.

Usage:
  minerva-trace-lint.sh <spec.md> <plan.md> [<alt-root>]
  minerva-trace-lint.sh --spec-only <spec.md> [<alt-root>]

Rules:
  1. A spec that names a status, report, doctor, health, probe, check or
     inventory outside a code fence, or that has a '## Fact ownership' section,
     needs a table there with an owner column and at least one data row. Every
     row names an owner. Column 2 of each row cites existing repo-relative
     paths in backticks, or reads 'none (grep: `<pattern>`)'. A flag or a word
     in backticks without '/', '.' or a glob character is not looked up.
  2. Every spec has '## Invariants': 'none', or lines that open with I<n>;
     an indented line may continue one.
  3. Every I<n> stands in the plan on a line that names its test ('test-',
     '.test.' or 'Test:'). The plan is a file of its own.
--spec-only skips rule 3.

Paths resolve against the git top level of the current directory, the git top
level of the spec, the folder that holds the nearest 'specs' folder above the
spec, and <alt-root> when it is given.

Exit codes: 0 ok, 1 refused (stderr names every miss), 2 usage error.
EOF
    exit 0 ;;
esac

spec_only=0
if [ "${1:-}" = "--spec-only" ]; then spec_only=1; shift; fi
spec="${1:-}"; plan=""
if [ "$spec_only" -eq 0 ]; then plan="${2:-}"; fi
alt="${3:-}"
if [ "$spec_only" -eq 1 ]; then alt="${2:-}"; fi
if [ ! -f "$spec" ] || { [ "$spec_only" -eq 0 ] && [ ! -f "$plan" ]; }; then
  echo "minerva-trace-lint: usage: minerva-trace-lint.sh <spec.md> <plan.md> [<alt-root>], or --spec-only <spec.md> [<alt-root>] (every named file must exist)" >&2
  exit 2
fi
root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"

spec_dir="$(CDPATH='' cd -- "$(dirname -- "$spec")" >/dev/null && pwd -P)" || exit 2
own="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$spec_dir" rev-parse --show-toplevel 2>/dev/null || true)"
bucket=""
case "$spec_dir/" in */specs/*) bucket="$spec_dir/"; bucket="${bucket%/specs/*}";; esac
where="$root"
for r in ${own:+"$own"} ${bucket:+"$bucket"} ${alt:+"$alt"}; do
  case " or $where or " in *" or $r or "*) ;; *) where="$where or $r";; esac
done

cited(){
  local r
  for r in "$root" "$own" "$bucket" "$alt"; do
    [ -n "$r" ] && [ -e "$r/$1" ] && return 0
  done
  return 1
}
line_ref='^(.*):([0-9]+(-[0-9]+)?)$'

missing=""
add(){ missing="${missing}  - $1
"; }

section(){
  awk -v want="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" '
    /^ *(```|~~~)/ { f = !f; if (insec) print; next }
    !f && /^##?[[:space:]]/ {
      h = tolower($0); sub(/^#+[[:space:]]+/, "", h); sub(/[[:space:]]+$/, "", h)
      sub(/[[:space:]]+#+$/, "", h); sub(/^[0-9]+[.)]?[[:space:]]+/, "", h)
      insec = ($0 ~ /^##[[:space:]]/ && h == want); next
    }
    insec { print }' "$spec"
}

surface_words='status|report|doctor|health|probe|check|inventory'
prose="$(awk '/^ *(```|~~~)/ { f = !f; next } !f { print }' "$spec")"
if printf '%s\n' "$prose" | grep -qiwE "$surface_words" \
   || printf '%s\n' "$prose" | grep -qiE '^##[[:space:]]+([0-9]+[.)]?[[:space:]]+)?fact ownership([[:space:]]+#+)?[[:space:]]*$'; then
  fo="$(section 'Fact ownership')"
  rows="$(printf '%s\n' "$fo" | awk -F'|' '
    /^[[:space:]]*\|/ {
      if (!hdr) { for (i = 2; i < NF; i++) if (tolower($i) ~ /owner/ && tolower($i) !~ /non-?owner/) { oc = i; break }; if (oc) hdr = 1; next }
      if ($0 ~ /^[[:space:]]*\|[-:| ]+\|[[:space:]]*$/) next
      f = $2; s = $3; o = $oc; gsub(/^[[:space:]]+|[[:space:]]+$/, "", f); gsub(/[[:space:]]/, "", o)
      if (o == "") print "!\t" f; else print f "\t" s
    }')"
  if [ -z "$rows" ]; then
    add "fact ownership: surface-shaped spec has no '## Fact ownership' table with an owner column and a data row"
  else
    while IFS="$(printf '\t')" read -r fact cell; do
      [ "$fact" = "!" ] && { add "fact ownership: row '$cell' names no owner"; continue; }
      # shellcheck disable=SC2016  # the backticks are literal delimiters
      printf '%s\n' "$cell" | grep -qE 'none \(grep: *`[^`]+`' && continue
      # shellcheck disable=SC2016  # the backticks are literal delimiters
      toks="$(printf '%s\n' "$cell" | grep -oE '`[^`]+`' | tr -d '`')"
      if [ -z "$toks" ]; then
        add "fact ownership: row '$fact' cites no backticked existing path and no 'none (grep: <pattern>)' record"
        continue
      fi
      npaths=0
      for t in $toks; do
        case "$t" in /*|..|../*|*/..|*/../*)
          npaths=$((npaths+1)); add "fact ownership: row '$fact' cites $t, which is not a path inside the repo"; continue;;
        esac
        case "$t" in -*) continue;; */*|*.*|*[*?[]*) ;; *) continue;; esac
        npaths=$((npaths+1))
        cited "$t" && continue
        if [[ "$t" =~ $line_ref ]] && cited "${BASH_REMATCH[1]}"; then
          add "fact ownership: row '$fact' cites $t; cite the file in backticks and name its function bare (no . or /): \`${BASH_REMATCH[1]}\` \`<function>\`"
          continue
        fi
        bare=""
        case "$t" in */*) ;; *) bare="; a bare file name: cite its repo-relative path";; esac
        add "fact ownership: row '$fact' cites $t, which does not exist under $where$bare"
      done
      [ "$npaths" -gt 0 ] || add "fact ownership: row '$fact' cites no backticked existing path and no 'none (grep: <pattern>)' record"
    done <<EOF
$rows
EOF
  fi
fi

inv="$(section 'Invariants' | grep -E '[^[:space:]]' || true)"
if [ -z "$inv" ]; then
  add "invariants: no '## Invariants' section (write 'none', or one I<n> line per one/never/always/every rule)"
elif printf '%s\n' "$inv" | grep -qvixE '[[:space:]]*none[[:space:].]*'; then
  ids="$(printf '%s\n' "$inv" | sed -nE 's/^[[:space:]]*([-*][[:space:]]+)?(\*\*)?(I[0-9]+)([^0-9].*)?$/\3/p' | sort -u)"
  [ -n "$ids" ] || add "invariants: section lists no I<n> lines"
  stray="$(printf '%s\n' "$inv" | grep -vE '^[[:space:]]*([-*][[:space:]]+)?(\*\*)?I[0-9]+([^0-9]|$)' | grep -E '^[[:space:]]*[-*][[:space:]]|^[^[:space:]]' || true)"
  [ -z "$stray" ] || add "invariants: a line is not an I<n> line, so no test can trace it: $(printf '%s\n' "$stray" | head -n1)"
  if [ "$spec_only" -eq 1 ]; then
    :
  elif [ "$spec" -ef "$plan" ]; then
    add "invariants: the plan is the spec itself, so no plan names a test for its I<n> lines; pass the plan file"
  else
    for id in $ids; do
      grep -wE "$id" "$plan" | grep -qE 'test-|\.test\.|[Tt]est:' \
        || add "invariants: $id has no plan line naming its acceptance test (test-*, *.test.*, or Test:)"
    done
  fi
fi

if [ -n "$missing" ]; then
  printf 'minerva-trace-lint: REFUSED — fix the spec or plan before hand-off. Missing:\n%s' "$missing" >&2
  exit 1
fi
echo "minerva-trace-lint: ok"
