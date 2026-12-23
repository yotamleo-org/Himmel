#!/usr/bin/env bash
# check-doc-terms.sh — the two prose invariants of the v1 adopter docs (llms.txt, docs/setup/install.md, docs/setup/migrating.md).
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/grep/sed/awk.
set -eu

repo_root() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR}/.git" ]; then
    printf '%s\n' "${CLAUDE_PROJECT_DIR}"
    return 0
  fi
  git rev-parse --show-toplevel
}

ROOT=$(repo_root)
DOCS=""
PLAIN_DOCS=""
plain_given=0
while [ "$#" -gt 0 ]; do
  if [ "$1" = "--plain" ]; then
    plain_given=1
    shift
    PLAIN_DOCS="$*"
    break
  fi
  DOCS="${DOCS:+$DOCS }$1"
  shift
done
if [ "$plain_given" -eq 1 ] && [ -z "$PLAIN_DOCS" ]; then
  echo "check-doc-terms: --plain needs at least one page" >&2
  exit 2
fi
if [ -z "$DOCS" ] && [ "$plain_given" -eq 0 ]; then
  DOCS="llms.txt docs/setup/install.md docs/setup/migrating.md"
fi
PLAIN_LIST="$ROOT/scripts/docs/plain-language-pages.txt"
if [ "$plain_given" -eq 0 ] && { [ -e "$PLAIN_LIST" ] || [ -L "$PLAIN_LIST" ]; }; then
  if [ ! -f "$PLAIN_LIST" ] || [ ! -r "$PLAIN_LIST" ]; then
    echo "check-doc-terms: cannot read plain-language page list: scripts/docs/plain-language-pages.txt" >&2
    exit 1
  fi
  list_rc=0
  list_raw=$(grep -v '^[[:space:]]*$' "$PLAIN_LIST") || list_rc=$?
  if [ "$list_rc" -gt 1 ]; then
    echo "check-doc-terms: cannot read plain-language page list: scripts/docs/plain-language-pages.txt" >&2
    exit 1
  fi
  PLAIN_DOCS=${list_raw//$'\n'/ }
fi

GENERIC_ENV="PATH HOME USER SHELL TMPDIR PWD LANG"

EXCLUDES=""
for doc in $DOCS; do
  EXCLUDES="$EXCLUDES :!$doc"
done

fail=0
report() {
  echo "check-doc-terms: FAIL $*" >&2
  fail=1
}

# shellcheck disable=SC2016  # the backticks in the sed script are markdown
prose_of() {
  awk '
    /^[ \t]*```/ { fenced = !fenced; print ""; next }
    fenced { print ""; next }
    { print }
  ' "$1" \
    | sed -e 's/`[^`]*`//g' \
          -e 's/\[[^]]*\/[^]]*\]([^)]*)//g' \
          -e 's/](\([^)]*\))//g'
}

for doc in $DOCS; do
  path="$ROOT/$doc"
  [ -f "$path" ] || { report "no such document: $doc"; continue; }

  bad=$(prose_of "$path" | awk '
    {
      n = split(carry " " $0, w, /[^A-Za-z-]+/)
      for (i = 2; i <= n; i++) {
        t = tolower(w[i])
        if (t ~ /^(install|saved|plugin)-profiles?$/) continue
        if (t !~ /^profiles?$/) continue
        p = (i > 1) ? tolower(w[i - 1]) : ""
        if (p != "install" && p != "saved" && p != "plugin")
          printf "%d: %s\n", NR, w[i]
      }
      carry = (n > 1) ? w[n] : ""
    }
  ')
  if [ -n "$bad" ]; then
    report "$doc: unqualified \"profile\" in prose (needs install-/saved-/plugin-):"
    printf '%s\n' "$bad" | sed 's/^/  line /' >&2
  fi
done

for doc in $DOCS; do
  path="$ROOT/$doc"
  [ -f "$path" ] || continue

  # shellcheck disable=SC2016  # markdown code-span delimiters, as above.
  tokens=$(grep -o '`[^`]*`' "$path" \
    | sed -e 's/^`//' -e 's/`$//' \
    | tr ' ' '\n' \
    | sed -e 's/[.,;:)]*$//' -e 's/^(//' \
    | sort -u)

  set -f
  for tok in $tokens; do
    case "$tok" in
      scripts/*|docs/*|templates/*|marketplace/*|plugins/*|.claude/*|.github/*)
        p=${tok%/}
        if [ ! -e "$ROOT/$p" ]; then
          report "$doc: names \`$tok\`, which does not exist in the tree"
        fi
        ;;
      [A-Z][A-Z0-9_]*)
        name=${tok%%=*}
        case " $GENERIC_ENV " in *" $name "*) continue ;; esac
        case "$name" in
          *_*)
            # shellcheck disable=SC2086  # $EXCLUDES is a deliberate word list
            if ! git -C "$ROOT" grep -qIw --fixed-strings -- "$name" -- $EXCLUDES 2>/dev/null; then
              report "$doc: names env var \`$tok\`, which appears nowhere else in the tree"
            fi
            ;;
        esac
        ;;
    esac
  done
  set +f
done

PLAIN_RULES='HIMMEL-[0-9]+|C[0-9]{1,3}($|[^A-Za-z0-9]|-[a-z])|npm-9 trap|build-verified|bash 3\.2-safe|was run on a clean|[Nn]ot tried here|(Checked|Tested|Verified|Tried|Ran|Installed) on a clean VM|(was|were) (checked|tested|verified|tried|installed) on a clean VM|[Ww]e( have)? (checked|tested|verified|tried|installed) on a clean VM'
for doc in $PLAIN_DOCS; do
  path="$ROOT/$doc"
  [ -f "$path" ] || { report "no such plain-language page: $doc"; continue; }
  grc=0
  hits=$(grep -n -E -- "(^|[^A-Za-z0-9])($PLAIN_RULES)" "$path") || grc=$?
  if [ "$grc" -gt 1 ]; then
    report "cannot read plain-language page: $doc"
    continue
  fi
  hits=$(printf '%s\n' "$hits" | cut -c1-120)
  if [ -n "$hits" ]; then
    report "$doc: internal wording on a user-facing page (ticket key, check code or verification history):"
    printf '%s\n' "$hits" | sed 's/^/  line /' >&2
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "check-doc-terms: OK — qualified \"profile\" + live references in: $DOCS${PLAIN_DOCS:+; plain language in: $PLAIN_DOCS}"
fi
exit "$fail"
