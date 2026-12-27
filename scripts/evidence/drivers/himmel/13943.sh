#!/usr/bin/env bash
# evidence: the evidence gate names the secret in the second file of a bundle and its rule, and starts the secret scanner exactly once for that bundle
# verify: fix
# mutate: scripts/evidence/gate.sh::printf '%s\n' "$gl_out" > "$gate_tmp/gl.found"
# shellcheck disable=SC2015,SC2016
set -u
# not-shown: the refusals of a bad scanner end, the other file kinds, and the file-by-file scan when the byte count of the scanner (https://github.com/gitleaks/gitleaks) does not match

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13943.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
fx="$w/repo"
b="$w/bundle"
mkdir -p "$fx" "$b/after" "$b/before" "$w/shim" || fail "fixture folders"
cp -R "$src/scripts" "$src/.gitleaks.toml" "$fx/" || fail "copy of the toolchain"
git init -q "$fx" || fail "git init"

made_up="$(printf 'shp%s_' at)$(printf '0a1b2c3d%.0s' 1 2 3 4)"
echo 'step one done' > "$b/after/transcript.txt"
printf 'step one done\n%s\n' "$made_up" > "$b/before/transcript.txt"

real="$(command -v gitleaks)" || fail "no scanner"
printf '%s\n' '#!/bin/sh' 'echo start >> "$EV_LOG"' 'exec "$EV_SCANNER" "$@"' > "$w/shim/gitleaks"
chmod +x "$w/shim/gitleaks"
: > "$w/log"
out="$(EV_LOG="$w/log" EV_SCANNER="$real" PATH="$w/shim:$PATH" bash "$fx/scripts/evidence/gate.sh" "$b" 2>&1)"
found="$(printf '%s\n' "$out" | grep '^EVIDENCE-GATE FINDING gitleaks:')"
starts="$(grep -c . "$w/log")"
echo "a bundle of 2 files: $starts scanner starts"
[ "$found" = "EVIDENCE-GATE FINDING gitleaks:shopify-access-token before/transcript.txt" ] || fail "the gate did not name the second file and its rule"
[ "$starts" -eq 1 ] || fail "$starts scanner starts for one bundle"
echo "EVIDENCE-CLAIM holds"
