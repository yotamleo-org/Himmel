#!/usr/bin/env bash
# evidence: a single review family declared in the operator config (claude, gemini or codex) resolves to a declared mode that the process environment cannot set, an unset or unrecognised value fails closed, claude-only stays a fallback, and a floor artifact relabelled to another family no longer verifies
# verify: fix
# mutate: scripts/handover/single-family.sh::claude|gemini|codex) emit declared "$single" ;;
# not-shown: a live isolated headless floor review (https://docs.claude.com/en/docs/claude-code/headless) and the full marker clear at a pushed head, which scripts/cr/test-clear-cr-marker.sh covers; this driver reads the resolver and the artifact signer only
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/handover/single-family.sh" ] || fail "scripts/handover/single-family.sh is absent: no config-driven single review family"
[ -f "$tree/scripts/handover/claude-floor.mjs" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12946.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/h"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export CR_FLOOR_KEY_DIR="$w/keys"
. "$tree/scripts/lib/load-dotenv.sh" || fail "load-dotenv"
cfg_dir="$(_himmel_policy_dir)" || fail "policy dir"
mkdir -p "$cfg_dir" || fail "fixture home"

resolve() {
    if [ -n "$1" ]; then printf '%s\n' "$1" > "$cfg_dir/config.json"; else rm -f "$cfg_dir/config.json"; fi
    bash "$tree/scripts/handover/single-family.sh" 2>/dev/null
}
bad=""
expect() {
    local want="$1" cfg="$2" got
    got="$(resolve "$cfg")"
    echo "   $cfg -> $got"
    [ "$got" = "$want" ] || bad="$bad [$cfg=>$got]"
}

echo "1. the resolver reads the operator config"
expect "mode=declared family=claude" '{"policy":{"CR_SINGLE_FAMILY":"claude"}}'
expect "mode=declared family=gemini" '{"policy":{"CR_SINGLE_FAMILY":"Gemini"}}'
expect "mode=declared family=codex" '{"policy":{"CR_SINGLE_FAMILY":"codex"}}'
expect "mode=declared family=gemini" '{"policy":{"CR_FLOOR_FALLBACK":"gemini-only"}}'
expect "mode=fallback family=claude" '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}'
expect "mode=none family=none" '{"policy":{}}'
expect "mode=none family=none" ''
expect "mode=invalid family=none" '{"policy":{"CR_SINGLE_FAMILY":"gpt"}}'
expect "mode=invalid family=none" '{"policy":{"CR_FLOOR_FALLBACK":"nonsense"}}'
expect "" 'not json'

echo "2. the process environment cannot declare a family"
printf '%s\n' '{"policy":{}}' > "$cfg_dir/config.json"
fb=claude-only
got="$(env CR_SINGLE_FAMILY=codex CR_FLOOR_FALLBACK=$fb \
    bash "$tree/scripts/handover/single-family.sh" 2>/dev/null)"
echo "   env family=codex fallback=claude-only, empty config -> $got"
[ "$got" = "mode=none family=none" ] || bad="$bad [env=>$got]"

echo "2b. a symlinked config and a worktree overlay cannot declare a family"
printf '%s\n' '{"policy":{"CR_SINGLE_FAMILY":"claude"}}' > "$w/real-config.json" || fail "real-config write"
rm -f "$cfg_dir/config.json"
ln -s "$w/real-config.json" "$cfg_dir/config.json" || fail "config symlink"
got="$(bash "$tree/scripts/handover/single-family.sh")"
echo "   symlinked config -> $got"
[ "$got" = "mode=none family=none" ] || bad="$bad [symlink=>$got]"
rm -f "$cfg_dir/config.json"
printf '%s\n' '{"policy":{}}' > "$cfg_dir/config.json"
got="$(CRITICS_JSON="$w/real-config.json" CRITICS_LOCAL_JSON="$w/real-config.json" bash "$tree/scripts/handover/single-family.sh")"
echo "   CRITICS_JSON and CRITICS_LOCAL_JSON naming a declaring file -> $got"
[ "$got" = "mode=none family=none" ] || bad="$bad [overlay-env=>$got]"

echo "3. a floor artifact relabelled to another family does not verify"
node "$tree/scripts/handover/claude-floor.mjs" init-key > "$w/init.out" 2>&1 || { cat "$w/init.out"; fail "floor key init failed"; }
h="0000000000000000000000000000000000000001"
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-1","dispatch_id":"d-1","model":"claude-floor","family":"claude","findings":[]}\n' "$h" "$h" "$h" > "$w/art.json"
printf '{"id":"d-1","status":"completed","outcome":{"is_error":false,"session_id":"s-1"}}\n' > "$w/row.json"
node "$tree/scripts/handover/claude-floor.mjs" sign "$w/art.json" "$w/row.json" > "$w/signed.json" || fail "signing the fixture artifact failed"
if node "$tree/scripts/handover/claude-floor.mjs" verify "$w/signed.json" 2>/dev/null; then echo "   untouched claude artifact verifies"; else bad="$bad [untouched-artifact-rejected]"; fi
jq -c '.model = "gemini-floor" | .family = "gemini"' "$w/signed.json" > "$w/relabel.json" || fail "relabel fixture"
if node "$tree/scripts/handover/claude-floor.mjs" verify "$w/relabel.json" 2>/dev/null; then
    echo "   relabelled gemini artifact verifies (wrong)"
    bad="$bad [relabel-accepted]"
else
    echo "   relabelled gemini artifact is refused"
fi

echo "4. a bare ledger row is no floor: only a signed artifact for the declared family at the head counts"
[ -f "$tree/scripts/cr/floor-provenance.sh" ] || fail "scripts/cr/floor-provenance.sh is absent: no shared floor provenance check"
r="$w/repo"; o="$w/origin.git"
git init -q --bare -b main "$o" || fail "fixture origin"
git init -q -b main "$r" || fail "fixture repo"
(
    cd "$r" && git config user.email t && git config user.name t && git config commit.gpgsign false &&
    printf 'a\n' > f && git add f && git commit -qm a && git remote add origin "$o" && git push -q origin main && git fetch -q origin &&
    git checkout -q -b br && printf 'b\n' >> f && git commit -qam b
) || fail "fixture commits"
fb="$(git -C "$r" rev-parse main)"; fh="$(git -C "$r" rev-parse HEAD)"
fd="$(git -C "$r" -c core.abbrev=10 diff --no-color --no-ext-diff "$fb...$fh" | git hash-object --stdin)"
mkdir -p "$r/.git/cr-floor"
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-2","dispatch_id":"d-2","model":"claude-floor","family":"claude","findings":[]}\n' "$fh" "$fb" "$fd" > "$w/fart.json"
printf '{"id":"d-2","status":"completed","outcome":{"is_error":false,"session_id":"s-2"}}\n' > "$w/frow.json"
node "$tree/scripts/handover/claude-floor.mjs" sign "$w/fart.json" "$w/frow.json" > "$r/.git/cr-floor/$fh.json" || fail "signing the floor fixture"
if (cd "$r" && bash "$tree/scripts/cr/floor-provenance.sh" --git-dir "$r/.git" --head "$fh" --family claude >/dev/null); then echo "   signed claude artifact accepted for claude"; else bad="$bad [floor-claude-rejected]"; fi
if (cd "$r" && bash "$tree/scripts/cr/floor-provenance.sh" --git-dir "$r/.git" --head "$fh" --family gemini >/dev/null); then bad="$bad [floor-gemini-accepted]"; else echo "   the same artifact is refused for gemini"; fi
jq -c '.model = "gemini-floor" | .family = "gemini"' "$w/fart.json" > "$w/gem.json" || fail "gemini fixture"
node "$tree/scripts/handover/claude-floor.mjs" sign "$w/gem.json" "$w/frow.json" > "$r/.git/cr-floor/$fh.json" || fail "signing the gemini-labelled fixture"
if (cd "$r" && bash "$tree/scripts/cr/floor-provenance.sh" --git-dir "$r/.git" --head "$fh" --family gemini >/dev/null); then bad="$bad [gemini-label-signed-with-claude-key-accepted]"; else echo "   a gemini-labelled artifact signed with the shared key is refused (no gemini dispatcher)"; fi
rm -f "$r/.git/cr-floor/$fh.json"
if (cd "$r" && bash "$tree/scripts/cr/floor-provenance.sh" --git-dir "$r/.git" --head "$fh" --family claude >/dev/null); then bad="$bad [bare-row-accepted]"; else echo "   a bare avail row with no artifact is refused"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
