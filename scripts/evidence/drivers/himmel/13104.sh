#!/usr/bin/env bash
# evidence: A T3 settings file written by provider-instances.sh marks its Claude and Codex worker instances, so with exactly their environment the worker check of the merge gates, the GO writer, the write fence and the station load guard refuse; with the environment of a chief or an auditor instance they do not.
# verify: fix
# mutate: scripts/t3/provider-instances.sh::if any(.[]; type == "object" and .name == "HIMMEL_CONSOLE_LEG") then
# shellcheck disable=SC2016
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
# not-shown: A real T3 thread (https://github.com/pingdotgg/t3code is not run).

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }
base="$(mktemp -d "$HOME/ev13104.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
mkdir -p "$base/root" "$base/go" "$base/bin" || setup_error dirs
[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree; } || setup_error "a throwaway repo"
tree="$PWD"
r="$base/repo"
mkdir -p "$r/scripts/himmelctl" || setup_error "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || setup_error "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || setup_error "fixture checkout: chokepoints.json"
printf '#!/bin/sh\necho "/stable/h1/$1.json"\n' > "$r/scripts/lanes/profile-settings.sh"
for f in t3/antigravity-profiles.sh codex/codex-profiles.sh; do
    printf '#!/bin/sh\ncase "$1" in --purposes) echo "{}" ;; --list) ;; *) exit 2 ;; esac\n' > "$r/scripts/$f"
done
chmod +x "$r/scripts/lanes/profile-settings.sh" || setup_error stubs
git -C "$r" init -q || setup_error "fixture checkout: git init"
printf '#!/bin/sh\nexit 1\n' > "$base/bin/gh"
chmod +x "$base/bin/gh"
printf '{"providerInstances":{"codex_worker-impl":{"driver":"codex","enabled":true}}}\n' > "$base/settings.json"
profiles=worker-impl,chief
profiles="$profiles,auditor"
env -i PATH="$PATH" HOME="$HOME" HIMMEL_TMP_ROOT="$base/root" T3_PI_PROFILES="$profiles" \
    bash "$r/scripts/t3/provider-instances.sh" --apply --settings-file "$base/settings.json" >"$base/gen.log" 2>&1 \
    || setup_error "the generator: $(tail -n 2 "$base/gen.log")"

for id in claudeAgent_worker-impl codex_worker-impl claudeAgent_chief claudeAgent_auditor; do
    jq -e --arg i "$id" '.providerInstances[$i].environment | type == "array"' "$base/settings.json" >/dev/null || setup_error "no instance $id with an environment"
done

sha="$(printf '0123%.0s' 1 2 3 4 5 6 7 8 9 10)"
refused() {
    local id="$1" kv no="" rc want
    local -a marks=()
    while IFS= read -r kv; do marks+=("$kv"); done < <(jq -r --arg i "$id" '.providerInstances[$i].environment[] | select(.name | startswith("HIMMEL_")) | "\(.name)=\(.value)"' "$base/settings.json")
    run() { env -u HIMMEL_CONSOLE_LEG -u HIMMEL_WORKER ${marks[@]+"${marks[@]}"} HIMMEL_REPO="$PWD" HANDOVER_DIR="$base/go" PATH="$base/bin:$PATH" "$@" >"$base/out" 2>&1; }
    run bash -c '. scripts/lib/go-gate.sh && chief_worker' || no="$no worker-check"
    case "$id" in
        claudeAgent_*) run bash -c 'exec -a claude bash -c "\"\$@\"; exit \$?" _ "$@"' _ bash scripts/handover/chief-kit/go.sh --contract yes 77 "$sha"; rc=$?; want="3 chief-spawned worker" ;;
        *) run bash scripts/handover/chief-kit/go.sh --contract yes 77 "$sha"; rc=$?; want="96 HIMMEL_CONSOLE_LEG" ;;
    esac
    { [ "$rc" = "${want%% *}" ] && grep -q "${want#* }" "$base/out"; } || { no="$no GO-writer"; echo "go.sh for $id: rc=$rc $(tail -n 1 "$base/out")" >> "$base/why"; }
    printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"git update-ref refs/remotes/origin/main HEAD"}}' "$PWD" > "$base/in"
    run bash scripts/hooks/block-worker-write-fence.sh < "$base/in"; rc=$?
    [ "$rc" = 2 ] || no="$no write-fence"
    printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"seq 9 | xargs -P 8 -n1 echo"}}' "$PWD" > "$base/in"
    run bash scripts/hooks/block-station-load-test.sh < "$base/in"; rc=$?
    [ "$rc" = 2 ] || no="$no load-guard"
    echo "${no# }"
}
for id in claudeAgent_worker-impl codex_worker-impl claudeAgent_chief claudeAgent_auditor; do
    no="$(refused "$id")"
    echo "instance $id: checks that do not treat it as a worker: ${no:-none}"
    case "$id" in
        *worker-impl) [ -z "$no" ] || { cat "$base/why" 2>/dev/null; fail "$id is not treated as a worker by: $no"; } ;;
        *) [ "$no" = "worker-check GO-writer write-fence load-guard" ] || fail "$id is treated as a worker by some check" ;;
    esac
done
echo "EVIDENCE-CLAIM holds"
