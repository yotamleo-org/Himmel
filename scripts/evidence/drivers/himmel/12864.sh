#!/usr/bin/env bash
# evidence: the vault clutter report counts a scratch folder and its bytes in a synthetic vault, accepts a zero-padded --max-files, and leaves the vault tree unchanged.
# not-shown: the other four classes, the linked count and the share column, covered by the shell suite
# not-shown: the file cap, resume and lock, and macOS bash 3.2
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

script=scripts/luna/vault-clutter-size.sh
[ -f "$script" ] || fail "the report script is not in this tree"

w="$(mktemp -d "${HOME:?}/ev-12864.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

v="$w/vault"
mkdir -p "$v/scratch" "$v/Notes" || fail "fixture folders"
printf 'abcde' >"$v/scratch/x.txt"
printf 'note' >"$v/Notes/n.md"
snap() { (cd "$v" && find . -print | sort && find . -type f -exec cksum {} + | sort); }
before="$(snap)"

out="$(bash "$script" --vault "$v" --out-dir "$w/out" --max-files 08 2>&1)"
rc=$?
echo "report exit code: $rc"
case "$out" in *"too great"*) fail "a zero-padded --max-files hit an octal error" ;; esac
[ "$rc" = 0 ] || [ "$rc" = 3 ] || fail "the report exited $rc"

row="$(awk -F'\t' '$1 == "scratch-and-screenshots" { print $2 " " $3 }' "$w/out/vault-clutter-size.tsv" 2>/dev/null)"
echo "scratch class (count bytes): ${row:-none}"
[ "$row" = "1 5" ] || fail "the scratch class row is not 1 file and 5 bytes"

[ "$(snap)" = "$before" ] || fail "the vault tree changed"
echo "EVIDENCE-CLAIM holds"
