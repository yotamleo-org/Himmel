#!/usr/bin/env bash
# scripts/himmel/install-runtime.sh - install the pinned himmel runtime by SHA-256; the active link is published last.
# standalone-cli: operator — run by hand to install or repair the station runtime; sync-primary.sh runs it before it advances HEAD.
# Usage: install-runtime.sh --pointer <file> [--archive <tgz> | --archive-dir <dir>] [--home <dir>]. Platform guard: POSIX bash 3.2+, Linux or macOS.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"

die()   { echo "install-runtime: $*" >&2; exit 1; }
usage() { echo "usage: install-runtime.sh --pointer <file> [--archive <tgz> | --archive-dir <dir>] [--home <dir>]" >&2; exit 2; }

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'
    else shasum -a 256 "$1" | awk '{ print $1 }'; fi
}
host_triple() {
    local os arch
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) return 1 ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) return 1 ;; esac
    echo "$os-$arch"
}
ptr_get() { awk -F= -v k="$1" '$1 == k { print substr($0, length(k) + 2); exit }' "$pointer"; }

pointer="" archive="" archive_dir="" home="${HIMMEL_RUNTIME_HOME:-}"
while [ $# -gt 0 ]; do
    case "$1" in
        --pointer)     [ $# -ge 2 ] || usage; pointer=$2; shift 2 ;;
        --archive)     [ $# -ge 2 ] || usage; archive=$2; shift 2 ;;
        --archive-dir) [ $# -ge 2 ] || usage; archive_dir=$2; shift 2 ;;
        --home)        [ $# -ge 2 ] || usage; home=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$pointer" ] && [ -f "$pointer" ] || usage
[ -z "$archive" ] || [ -z "$archive_dir" ] || usage
[ -n "$archive_dir" ] || archive_dir=${HIMMEL_RUNTIME_ARCHIVE_DIR:-}
[ -n "$home" ] || home="${HOME:?}/.himmel/runtime"

triple=${HIMMEL_RUNTIME_TRIPLE:-$(host_triple)} || die "unsupported platform $(uname -s)/$(uname -m)"
version=$(ptr_get version)
want=$(ptr_get "sha256.$triple")
case "$version" in ''|*[!A-Za-z0-9._-]*) die "pointer has no usable version" ;; esac
case "$want" in *[!0-9a-f]*) die "pointer digest for $triple is not lowercase hex" ;; esac
[ "${#want}" -eq 64 ] || die "pointer has no sha256 digest for $triple"

mkdir -p "$home" || die "cannot create $home"
home=$(cd -P "$home" && pwd) || die "cannot resolve $home"
tmp="$(tmpdir)" || die "cannot create a scratch directory"
trap 'rm -rf "$tmp"' EXIT

name="himmel-$version-$triple"
if [ -z "$archive" ]; then
    if [ -n "$archive_dir" ]; then
        archive="$archive_dir/$name.tar.gz"
    else
        archive="$tmp/$name.tar.gz"
        base=${HIMMEL_RUNTIME_RELEASE_BASE:-https://github.com/yotamleo-org/Himmel/releases/download/core} # env-literal-ok: the project's own release host
        curl -fsSL --proto '=https' -o "$archive" "$base/$version/$name.tar.gz" \
            || die "download of $name.tar.gz failed"
    fi
fi
[ -f "$archive" ] || die "no archive at $archive"

member="$name/himmel"
listing=$(tar -tzf "$archive" 2>/dev/null) || die "cannot list $archive"
grep -qxF -- "$member" <<<"$listing" || die "archive does not hold $member"
mkdir -p "$tmp/x" || die "cannot create a scratch directory"
tar -xzf "$archive" -C "$tmp/x" "$member" 2>/dev/null || die "cannot extract $member"
bin="$tmp/x/$member"
{ [ -f "$bin" ] && [ ! -L "$bin" ]; } || die "$member is not a regular file"
got=$(sha256_of "$bin")
[ "$got" = "$want" ] || die "digest mismatch for $triple: archive member $got, pointer $want; nothing installed"

publish() {
    local dest="$home/store/$want" prev
    mkdir -p "$dest" "$home/provenance" || return 1
    [ ! -d "$home/active" ] || return 1
    if [ -L "$dest/himmel" ]; then rm -f "$dest/himmel" || return 1; fi
    [ ! -d "$dest/himmel" ] || return 1
    if [ -f "$dest/himmel" ] && [ ! -L "$dest/himmel" ] && [ "$(sha256_of "$dest/himmel")" = "$want" ]; then
        chmod 755 "$dest/himmel" || return 1
    else
        cp "$bin" "$dest/himmel.new.$$" && chmod 755 "$dest/himmel.new.$$" && mv -f "$dest/himmel.new.$$" "$dest/himmel" || return 1
    fi
    printf 'sha256=%s\nversion=%s\ntriple=%s\narchive=%s\n' "$want" "$version" "$triple" "$name.tar.gz" \
        | atomic_write "$home/provenance/$want" || return 1
    prev=$(readlink "$home/active" 2>/dev/null) || prev=""
    if [ -n "$prev" ] && [ "$prev" != "$dest/himmel" ]; then
        ln -s "$prev" "$home/.previous.$$" && mv -f "$home/.previous.$$" "$home/previous" || return 1
    fi
    ln -s "$dest/himmel" "$home/.active.$$" && mv -f "$home/.active.$$" "$home/active"
}
with_lock "$home/.install.lock" publish || die "publish failed"
echo "install-runtime: active $version $triple sha256=$want"
