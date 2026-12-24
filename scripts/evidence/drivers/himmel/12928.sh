#!/usr/bin/env bash
# verify: feature
# evidence: a new Claude launch profile with no Codex or Antigravity decision fails the profile matrix check
# not-shown: registry emission (emit stays false in slice 1) and any live launch (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/lanes/profile-matrix.mjs::no decision recorded
set -u

tmp="$(mktemp -d "${TMPDIR:?}/ev-profile-matrix.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

fail() {
    echo "EVIDENCE-CLAIM fails: $1"
    exit 1
}
show_err() {
    [ ! -s "$tmp/err" ] || cat "$tmp/err"
}
matrix() {
    node "$tmp/scripts/lanes/profile-matrix.mjs" "$@" --root "$tmp" > "$tmp/out" 2> "$tmp/err"
}

mkdir -p "$tmp/scripts/lanes" "$tmp/scripts/t3" "$tmp/scripts/codex" "$tmp/scripts/docs" "$tmp/scripts/verify" "$tmp/scripts/hooks" "$tmp/.codex" "$tmp/.agents" "$tmp/docs"
for f in scripts/lanes/plugin-profiles.json scripts/lanes/lanes.json scripts/t3/antigravity-profiles.json scripts/codex/codex-profiles.json \
    scripts/verify/t3code-on-vm.sh scripts/docs/gen-profiles-catalog.sh \
    scripts/hooks/antigravity-hook-adapter.sh .codex/hooks.json .codex/run-hook.sh .codex/codex-hook-adapter.sh; do
    cp "$f" "$tmp/$f" 2> "$tmp/err" || { show_err; fail "cannot copy $f"; }
done
for f in scripts/lanes/profile-matrix.mjs scripts/lanes/profile-matrix.json scripts/lanes/profile-launch-proof.json scripts/lanes/plugin-profiles.mjs scripts/lanes/routing-table.json .agents/skills.json; do
    [ ! -f "$f" ] || cp "$f" "$tmp/$f" || fail "cannot copy $f"
done
for d in .agents/skills scripts/hooks scripts/lib; do
    [ ! -d "$d" ] || { mkdir -p "$tmp/$d" && cp -R "$d/." "$tmp/$d"; } || fail "cannot copy $d"
done
[ -f "$tmp/scripts/lanes/profile-matrix.mjs" ] || fail "no profile matrix generator"

echo "1. a new Claude profile with no decision"
next="$(jq '.profiles.zeta = (.profiles["lane-impl"] | del(.gateAllow, .denyTools, .disableWorkflows, .previewBrowser))' "$tmp/scripts/lanes/plugin-profiles.json")" || fail "cannot add the zeta profile"
printf '%s\n' "$next" > "$tmp/scripts/lanes/plugin-profiles.json"
matrix --check
rc=$?
show_err
[ "$rc" -eq 1 ] || fail "--check exited $rc for an undecided profile, wanted 1"
grep -q 'zeta/codex' "$tmp/err" || fail "--check did not name zeta/codex"
grep -q 'zeta/antigravity' "$tmp/err" || fail "--check did not name zeta/antigravity"

echo "2. the same profile with a decision on each harness"
next="$(jq '.decisions.zeta = {antigravity: {state: "not-applicable", reason: "evidence driver profile"}, codex: {state: "not-applicable", reason: "evidence driver profile"}}' \
    "$tmp/scripts/lanes/profile-matrix.json")" || fail "cannot add the zeta decisions"
printf '%s\n' "$next" > "$tmp/scripts/lanes/profile-matrix.json"
matrix --write || { show_err; fail "--write failed with every profile decided"; }
matrix --check || { show_err; fail "--check failed after --write"; }
grep -q 'zeta' "$tmp/docs/profiles-matrix.md" || fail "the page has no zeta row"

echo "EVIDENCE-CLAIM holds"
