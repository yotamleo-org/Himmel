#!/usr/bin/env bash
# Says which of the checks that only some files need a change touches.
# Platform guard: bash 3.2+, git.
set -uo pipefail
case "${1:-}" in
''|-h|--help)
  cat <<'EOF'
touched.sh: name each of the given checks that the change <base>..HEAD touches, as <check>=true.
Usage: touched.sh <base> <check>...
Checks: core, controlplane, config-ui-e2e (the paths in the workflow of that name), arch, program.
Exit: 0 answered, 2 usage, or the base or a list cannot be read.
EOF
  exit 2 ;;
esac
base="$1"; shift
here="$(cd "$(dirname "$0")" && pwd)" || exit 2
die() { echo "touched: $*" >&2; exit 2; }
git rev-parse -q --verify "$base^{commit}" > /dev/null || die "no commit $base here"

listed() {
  awk '
    /^jobs:/ { exit }
    /^  [a-z_]+:/ { on = ($1 == "pull_request:"); next }
    on && /^    [a-z]+:/ { paths = ($1 == "paths:"); next }
    on && paths && /^      - / { gsub(/^      - |\047|"/, ""); print ":(top,glob)" $0 }' "$here/../../.github/workflows/$1.yml"
}
say() {
  local check="$1" rc=0; shift
  [ "$#" -gt 0 ] || die "no files are listed for $check"
  git diff --quiet --no-renames "$base" HEAD -- "$@" || rc=$?
  case "$rc" in 0) ;; 1) echo "$check=true" ;; *) die "cannot compare with $base" ;; esac
}

for check in "$@"; do
  case "$check" in
    core | controlplane | config-ui-e2e)
      files=()
      while IFS= read -r f; do files+=("$f"); done < <(listed "$check")
      say "$check" ${files[@]+"${files[@]}"} ;;
    arch) say arch :/packaging/aur :/scripts/release/build-tarball.sh :/.github/workflows/pr.yml ;;
    program)
      rc=0; bash "$here/check-phase-program.sh" needed "$base" || rc=$?
      case "$rc" in 0) echo program=true ;; 1) ;; *) die "the program check gave no answer" ;; esac ;;
    *) die "no check has the name $check" ;;
  esac
done
