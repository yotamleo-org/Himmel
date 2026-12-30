#!/usr/bin/env bash
# scripts/himmel/pointer.sh - the maintainer pointer: pin a himmel core release by the SHA-256 of each platform binary and manifest.
# standalone-cli: operator — run by a maintainer after a core/v* release to lock or unlock scripts/himmel/runtime.pointer.
# Usage: pointer.sh lock <version> <SHA256SUMS.bin> [--out <file>] | unlock [--out <file>] | show [<file>]. Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"

die()   { echo "pointer: $*" >&2; exit 1; }
usage() { echo "usage: pointer.sh lock <version> <SHA256SUMS.bin> [--out <file>] | unlock [--out <file>] | show [<file>]" >&2; exit 2; }

out="$HERE/runtime.pointer"
[ $# -ge 1 ] || usage
cmd=$1; shift
case "$cmd" in
    lock)
        [ $# -ge 2 ] || usage
        version=$1 sums=$2; shift 2
        while [ $# -gt 0 ]; do
            case "$1" in --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;; *) usage ;; esac
        done
        case "$version" in ''|*[!A-Za-z0-9._-]*) die "version $version is not usable" ;; esac
        [ -f "$sums" ] || die "no checksum file at $sums"
        body="locked=1
version=$version"
        for triple in linux-amd64 linux-arm64 darwin-arm64 darwin-amd64; do
            digest=$(awk -v n="himmel-$triple" '$2 == n { print $1; exit }' "$sums")
            [ -n "$digest" ] || [ "$triple" = darwin-amd64 ] || die "$sums has no digest for himmel-$triple"
            [ -n "$digest" ] || continue
            case "$digest" in ''|*[!0-9a-f]*) die "$sums has no digest for himmel-$triple" ;; esac
            [ "${#digest}" -eq 64 ] || die "digest for himmel-$triple is not 64 hex characters"
            manifest=$(awk -v n="manifest-$triple" '$2 == n { print $1; exit }' "$sums")
            case "$manifest" in *[!0-9a-f]*) die "invalid digest for manifest-$triple" ;; esac
            [ "${#manifest}" -eq 64 ] || die "$sums needs a SHA-256 for manifest-$triple"
            body="$body
sha256.$triple=$digest
manifest.$triple=$manifest"
        done
        printf '%s\n' "$body" | atomic_write "$out" || die "cannot write $out"
        echo "pointer: locked $version in $out"
        ;;
    unlock)
        while [ $# -gt 0 ]; do
            case "$1" in --out) [ $# -ge 2 ] || usage; out=$2; shift 2 ;; *) usage ;; esac
        done
        rm -f -- "$out" || die "cannot remove $out"
        echo "pointer: unlocked, removed $out"
        ;;
    show)
        [ $# -le 1 ] || usage
        [ $# -eq 0 ] || out=$1
        [ -f "$out" ] || { echo "pointer: unlocked (no $out)"; exit 0; }
        cat "$out"
        ;;
    *) usage ;;
esac
