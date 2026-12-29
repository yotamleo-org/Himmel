#!/usr/bin/env bash
# evidence: the recorder's planted fault can take a line out of a Go file: the file is then parse-checked, and a line whose removal no longer parses is refused.
# verify: fix
# mutate: scripts/evidence/record.sh::*.go) command -v gofmt
# not-shown: a whole recording with a Go target, which the pull request that follows this one shows (https://github.com/yotamleo-org/Himmel/pull/8681); Go checks that need outside modules; and macOS. Requires Go and Git.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
go version || { echo "setup: go is required" >&2; exit 2; }
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
here="$PWD/scripts/evidence"
apply="$(sed -n '/^apply_mutant() {/,/^}/p' scripts/evidence/record.sh)"
[ -n "$apply" ] || fail "no apply_mutant at this ref"
{
    cat <<'EOF'
set -uo pipefail
refuse() { echo "refused: $1"; exit 3; }
EOF
    printf '%s\n' "$apply" apply_mutant
} > "$w/plant.sh" || exit 2

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
g() { HOME="$w" XDG_CONFIG_HOME="$w" GIT_CONFIG_NOSYSTEM=1 git -C "$w/repo" -c user.name=Fixture -c user.email=fixture "$@"; }
mkdir -p "$w/repo" "$w/scratch" || exit 2
g init -q && g commit -q --allow-empty -m base && base="$(g rev-parse HEAD)" || exit 2
printf 'package mod\n\nvar added = []string{\n\t"go-row",\n}\n' > "$w/repo/mod.go"
g add -A && g commit -q -m head && ref="$(g rev-parse HEAD)" || exit 2

plant() {
    rm -rf "$w/work"
    cp -R "$w/repo" "$w/work" || exit 2
    out="$(ROOT="$w/repo" HERE="$here" mutate="$1" run="$w" base="$base" ref="$ref" bash "$w/plant.sh")"
    rc=$?
    printf '   %s: exit %s %s\n' "$1" "$rc" "$out"
}

echo "a line that leaves the file parsing"
plant mod.go:4
[ "$rc" -eq 0 ] || fail "the Go line was not taken out"
! grep -q go-row "$w/work/mod.go" || fail "the line is still there"

echo "control: a line whose removal does not parse"
plant mod.go:3
[ "$rc" -eq 3 ] && [ "$out" = "refused: mutate-invalid" ] || fail "a file that no longer parses was not refused"

echo "EVIDENCE-CLAIM holds"
