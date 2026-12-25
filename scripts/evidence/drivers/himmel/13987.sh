#!/usr/bin/env bash
# evidence: the npm signature check reads a committed package outside scripts, names its folder and refuses the push when it cannot verify it.
# verify: fix
# mutate: scripts/hooks/check-npm-audit-signatures.sh::while IFS= read -r -d
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13987.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

pkg="$tmp/repo/plugins/demo"
mkdir -p "$pkg" || fail "the fixture folder could not be made"
printf '%s\n' '{"name":"p","dependencies":{"leftpad":"1.0.0"}}' > "$pkg/package.json"
{ git -C "$tmp/repo" init -q && git -C "$tmp/repo" add plugins; } || fail "the fixture repository could not be made"

out="$(cd "$tmp/repo" && HOME="$tmp" bash "$repo/scripts/hooks/check-npm-audit-signatures.sh" 2>&1)"; rc=$?
printf 'rc %s\n%s\n' "$rc" "$(printf '%s\n' "$out" | sed "s|$tmp|<tmp>|g")"

printf '%s\n' "$out" | grep -qx "     plugins/demo" || fail "the folder outside scripts is not named among the folders read"
[ "$rc" -eq 1 ] || fail "the push is not refused"

echo "EVIDENCE-CLAIM holds"
