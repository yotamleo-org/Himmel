#!/usr/bin/env bash
# scripts/himmel/build-phase-program.sh - build the himmel program of one commit for every system, the same bytes on every machine.
# standalone-cli: operator — run by hand or by the GitHub check to get the program and its digests.
# Usage: build-phase-program.sh <commit> <out-dir>. Prints one <system>_<machine>=<sha256> line for each system. Platform guard: POSIX bash 3.2+, git, go 1.21 or later.
set -uo pipefail

die() { echo "build-phase-program: $*" >&2; exit 1; }
[ $# -eq 2 ] || { echo "usage: build-phase-program.sh <commit> <out-dir>" >&2; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
# shellcheck source=../lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 1
commit=$(git -C "$root" rev-parse --verify --quiet "$1^{commit}") || die "no commit $1 here"
mkdir -p "$2" || die "cannot create $2"
out=$(cd "$2" && pwd) || die "cannot enter $2"
tmp=$(tmpdir) || die "cannot create a scratch directory"
trap 'cd "$root"; git -C "$root" worktree remove --force "$tmp/src" >/dev/null 2>&1 || :; rm -rf "$tmp"' EXIT
git -C "$root" worktree add --quiet --detach "$tmp/src" "$commit" || die "cannot check out $commit"
cd "$tmp/src/core" || die "$commit has no folder core"
toolchain=$(awk '$1 == "go" { print $2; exit }' go.mod) && [ -n "$toolchain" ] || die "core/go.mod names no Go version"
export GOTOOLCHAIN="go$toolchain" CGO_ENABLED=0 GOFLAGS='' GOWORK=off GOENV=off GOAMD64=v1 GOARM64=v8.0 GOEXPERIMENT=''
for system in darwin_arm64 linux_amd64 linux_arm64; do
    os=${system%_*} machine=${system#*_}
    file=$out/himmel-$os-$machine
    GOOS=$os GOARCH=$machine go build -trimpath -buildvcs=true -ldflags='-s -w -X himmel/core/internal/cli.Version=v0.0.0-ci' -o "$file" ./cmd/himmel || die "the build for $system failed"
    info=$(go version -m "$file") || die "cannot read $file"
    case "$info" in
        *"vcs.revision=$commit"*vcs.modified=false*) ;;
        *) die "$file does not name the clean commit $commit" ;;
    esac
    if command -v sha256sum >/dev/null 2>&1; then sum=$(sha256sum < "$file"); else sum=$(shasum -a 256 < "$file"); fi || die "cannot take the digest of $file"
    printf '%s=%s\n' "$system" "${sum%% *}"
done
