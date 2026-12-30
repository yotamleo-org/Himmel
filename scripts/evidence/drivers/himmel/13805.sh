#!/usr/bin/env bash
# evidence: The runtime store contains the checks and registry beside the program. A damaged upgrade leaves the previous runtime usable.
# verify: feature
# mutate: scripts/himmel/install-runtime.sh::runtime-release.py
# not-shown: project activation and the real Go hook, exercised separately by the installer suite (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || exit 2
work=$(tmpdir) || exit 2
trap 'rm -rf "$work"' EXIT
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) exit 2 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; arm64|aarch64) arch=arm64 ;; *) exit 2 ;; esac
triple=$os-$arch
name=himmel-v1-$triple
stage=$work/$name
mkdir -p "$stage/scripts/hooks" "$stage/scripts/guardrails" "$stage/scripts/harnesses" "$stage/registry" || exit 2
printf '#!/bin/sh\necho ready\n' > "$stage/himmel"
echo 'exit 0' > "$stage/scripts/hooks/check.sh"
echo '{"guards":[{"id":"check","script":"check.sh"}]}' > "$stage/scripts/guardrails/guards.json"
echo '{}' > "$stage/scripts/harnesses/claude.json"
echo '{"format":1,"groups":[{"id":"stub","event":"PreToolUse","members":[{"guard":"check","script":"scripts/hooks/check.sh"}]}]}' > "$stage/registry/guards.index.json"
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'; }
files=(himmel scripts/hooks/check.sh scripts/guardrails/guards.json scripts/harnesses/claude.json registry/guards.index.json)
for f in "${files[@]}"; do
    printf '%s %s\n' "$f" "$(sha "$stage/$f")"
done | jq -Rn '{files: [inputs | split(" ") | {key:.[0],value:.[1]}] | from_entries}' > "$stage/manifest.json" || exit 2
printf 'version=v1\nsha256.%s=%s\nmanifest.%s=%s\n' "$triple" "$(sha "$stage/himmel")" "$triple" "$(sha "$stage/manifest.json")" > "$work/pointer"
install_release() {
    tar -C "$work" -czf "$work/release.tar.gz" "$name" || exit 2
    bash scripts/himmel/install-runtime.sh --pointer "$work/pointer" --archive "$work/release.tar.gz" --home "$work/runtime"
}
install_release || fail "cannot install a complete release"
target=$(readlink "$work/runtime/active") || fail "no active program"
for f in manifest.json "${files[@]}"; do
    [ -f "${target%/*}/$f" ] || fail "missing $f"
    cmp "$stage/$f" "${target%/*}/$f" || fail "changed $f"
done
echo 'The active release includes the verified manifest, registry and check.'
printf '\n' >> "$stage/scripts/hooks/check.sh"
if install_release; then fail "accepted an altered check"; fi
[ "$(readlink "$work/runtime/active")" = "$target" ] || fail "changed the active program"
[ "$("$work/runtime/active")" = ready ] || fail "previous program unusable"
echo 'The previous program still runs after a failed upgrade.'
echo 'EVIDENCE-CLAIM holds'
