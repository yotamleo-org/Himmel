#!/usr/bin/env bash
# evidence: a tool that archives a project record asks vault-archive.sh for its folder and gets 40-Archive/himmel/, created on first use, while an old flat archive is listed and left where it is.
# not-shown: a real vault, which workers never touch
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tool=scripts/luna/vault-archive.sh
[ -f "$tool" ] || fail "$tool does not exist"

w="$(mktemp -d "${HOME:?}/ev-12855.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

vault="$w/vault"
arc="$vault/40-Archive"
mkdir -p "$arc/old-project" || fail "fixture folders"
printf 'old\n' > "$arc/old-project/README.md"
printf 'flat\n' > "$arc/flat-note.md"
before="$(cd "$vault" && find . -type f | LC_ALL=C sort)"

bad=""
got="$(bash "$tool" dir "$vault" himmel 2>&1)"; rc=$?
echo "dir himmel -> ${got#"$vault"/}"
[ "$rc" -eq 0 ] && [ "$got" = "$arc/himmel" ] && [ -d "$arc/himmel" ] || bad="$bad [dir himmel]"

listing="$(bash "$tool" list "$vault" 2>&1)"; rc=$?
printf '%s\n' "$listing" | grep -E '^(himmel|personal|legacy-flat):'
[ "$rc" -eq 0 ] && printf '%s\n' "$listing" | grep -q '^legacy-flat: 2$' \
    && printf '%s\n' "$listing" | grep -q 'flat-note.md' && printf '%s\n' "$listing" | grep -q 'old-project' || bad="$bad [flat entries reported]"

after="$(cd "$vault" && find . -type f | LC_ALL=C sort)"
[ "$before" = "$after" ] && [ -f "$arc/flat-note.md" ] || bad="$bad [flat files stayed put]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
