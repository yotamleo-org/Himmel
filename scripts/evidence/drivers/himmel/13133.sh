#!/usr/bin/env bash
# evidence: a write deny added to the hand worker-impl role makes its Antigravity cell not-applicable and fails the profile matrix check, an exclusion added to the Antigravity design bundle changes the Codex design proof hash, and an enable that is not a list is a named problem.
# verify: fix
# mutate: scripts/lanes/profile-matrix.mjs::if (blocked) Object.assign(cell, {
# not-shown: a live Codex or Antigravity launch, and a recorded proof row, since profile-launch-proof.json is still empty (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
[ -f scripts/lanes/profile-matrix.mjs ] || fail "no profile matrix generator at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13133.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

fresh() {
    local f
    rm -rf "$w/tree"
    for f in scripts/lanes/plugin-profiles.json scripts/lanes/profile-matrix.json scripts/lanes/profile-launch-proof.json scripts/lanes/lanes.json \
        scripts/t3/antigravity-profiles.json scripts/codex/codex-profiles.json scripts/verify/t3code-on-vm.sh docs/profiles-matrix.md \
        scripts/hooks/antigravity-hook-adapter.sh .codex/hooks.json .codex/run-hook.sh .codex/codex-hook-adapter.sh; do
        mkdir -p "$w/tree/$(dirname "$f")"
        cp "$f" "$w/tree/$f" || { echo "setup: cannot copy $f"; exit 2; }
    done
    [ ! -d .agents ] || cp -R .agents "$w/tree/.agents" || { echo "setup: cannot copy .agents"; exit 2; }
}
matrix() { node scripts/lanes/profile-matrix.mjs "$@" --root "$w/tree" > "$w/out" 2> "$w/err"; }
edit() {
    jq "$2" "$w/tree/$1" > "$w/next" || { echo "setup: cannot edit $1"; exit 2; }
    cp "$w/next" "$w/tree/$1" || { echo "setup: cannot write $1"; exit 2; }
}
cell() {
    matrix --json || { cat "$w/err" >&2; return 1; }
    jq -r --arg p "$1" --arg h "$2" ".cells[] | select(.profile == \$p and .harness == \$h) | $3" "$w/out"
}
bad=""

echo "== 1. the hand worker-impl cell, Claude-only denies alone (control)"
fresh
got="$(cell worker-impl antigravity .decision)" || fail "--json exited nonzero"
matrix --check; rc=$?
echo "worker-impl/antigravity: $got, --check exit $rc"
if [ "$got" != hand ] || [ "$rc" -ne 0 ]; then bad="$bad control-hand"; fi

echo "== 2. the same role with a Write deny Antigravity cannot enforce"
edit scripts/lanes/plugin-profiles.json '.profiles["worker-impl"].disallowedTools = ["Write"]'
got="$(cell worker-impl antigravity '"\(.decision): \(.reason)"')" || fail "--json exited nonzero"
matrix --check; rc=$?
echo "worker-impl/antigravity: $got, --check exit $rc"
[ "$got" = "not-applicable: restriction disallowedTools has no enforcement on antigravity" ] || bad="$bad hand-restriction-dropped"
[ "$rc" -eq 1 ] || bad="$bad check-passed-silently"

echo "== 3. the Codex design proof hash and its Antigravity parent"
fresh
before="$(cell design codex .entryHash)" || fail "--json exited nonzero"
edit scripts/t3/antigravity-profiles.json '.profiles.design.purpose = "a purpose edit"'
purpose="$(cell design codex .entryHash)" || fail "--json exited nonzero"
edit scripts/t3/antigravity-profiles.json '.profiles.design.excludePlugins += ["frontend-design@claude-plugins-official"]'
after="$(cell design codex .entryHash)" || fail "--json exited nonzero"
echo "before $before"
echo "parent purpose edited: $([ "$purpose" = "$before" ] && echo same || echo changed)"
echo "parent exclusion added: $([ "$after" = "$before" ] && echo same || echo changed)"
[ "$purpose" = "$before" ] || bad="$bad purpose-changed-hash"
[ "$after" != "$before" ] || bad="$bad parent-not-hashed"

echo "== 4. an enable that is not a list"
fresh
edit scripts/lanes/plugin-profiles.json '.profiles["lane-impl"].enable = 5'
matrix --check; rc=$?
echo "exit $rc: $(grep -m1 -E 'lane-impl\.enable|TypeError' "$w/err")"
if [ "$rc" -ne 1 ] || [ "$(cat "$w/err")" != "profile-matrix: lane-impl.enable: must be a list of strings" ]; then bad="$bad enable-diagnostic"; fi

echo
[ -z "$bad" ] || fail "the matrix did not behave as claimed:$bad"
echo "EVIDENCE-CLAIM holds"
