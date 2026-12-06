#!/usr/bin/env bash
# check-doc-terms.sh — the two prose invariants of the v1 adopter docs
# (llms.txt, docs/setup/install.md, docs/setup/migrating.md).
#
#   1. QUALIFIED "PROFILE". "Profile" names three unrelated things in himmel —
#      the INSTALL profile (which manifest items are desired), the SAVED
#      install-profile file (*.install-profile.json, a preset of wizard
#      answers), and the PLUGIN profile (lean|full marketplace sets). An
#      adopter who reads a bare "profile" has no way to know which. So in these
#      docs every prose occurrence must be qualified: install / saved / plugin.
#      Code spans, fenced blocks and link targets are exempt — a flag really is
#      spelled `--profile` and a directory really is `docs/setup/profiles/`;
#      the rule is about sentences, not identifiers.
#
#   2. REFERENCES EXIST. Every repo path and every env var these docs name in a
#      code span has to be real. A checklist that tells an adopter to set a
#      flag that no longer exists is worse than no checklist.
#
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/grep/sed/awk.
#
# Usage: bash scripts/docs/check-doc-terms.sh [<file> ...]
#        (default: the three v1 docs)
# Exit:  0 = both invariants hold, 1 = at least one violation (all are printed).
set -eu

repo_root() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "${CLAUDE_PROJECT_DIR}/.git" ]; then
    printf '%s\n' "${CLAUDE_PROJECT_DIR}"
    return 0
  fi
  git rev-parse --show-toplevel
}

ROOT=$(repo_root)
if [ "$#" -gt 0 ]; then
  DOCS="$*"
else
  DOCS="llms.txt docs/setup/install.md docs/setup/migrating.md"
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

if [ "$fail" -eq 0 ]; then
  echo "check-doc-terms: OK — qualified \"profile\" + live references in: $DOCS"
fi
exit "$fail"
