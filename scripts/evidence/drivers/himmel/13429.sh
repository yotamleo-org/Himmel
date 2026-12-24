#!/usr/bin/env bash
# evidence: the T3 entry of worker-impl lists every server of the profile but the message bus, the t3-relay entry and the file terminal launches use still list it.
# verify: fix
# mutate: scripts/t3/provider-instances.sh::mp="$(bus_free "$p" "$mp")"
set -u
# not-shown: a live T3 server (https://github.com/pingdotgg/t3code), the process count of a running worker, and what the hooks do in a T3 thread

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
REPO="$PWD"
. "$REPO/scripts/lib/prim.sh" || fail "no scripts/lib/prim.sh"
W="$(tmpdir)" || fail "no scratch"
trap 'rm -rf "$W"' EXIT

mkdir -p "$W/home" "$W/tmp"
export HOME="$W/home" HIMMEL_TMP_ROOT="$W/tmp" HIMMEL_PROFILE_SETTINGS_DIR="$W/profiles"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/none.sh"
printf '{"providerInstances":{}}\n' > "$W/settings.json"

export T3_PI_RESOLVER=''
export T3_PI_PROFILES='worker-impl,t3-relay'
export T3_PI_AGY_PROFILES="$W/none.sh"
export T3_PI_CODEX_PROFILES="$W/none.sh"
bash "$REPO/scripts/t3/provider-instances.sh" --apply --settings-file "$W/settings.json" > "$W/out" 2>&1 \
    || { cat "$W/out"; fail "the entry script failed"; }

servers() {
    local f
    f="$(jq -r --arg i "claudeAgent_$1" '.providerInstances[$i].config.launchArgs' "$W/settings.json" | sed -n 's/.*--mcp-config \([^ ]*\) --strict-mcp-config.*/\1/p')"
    jq -c '.mcpServers | keys | sort' "$f"
}
got="$(servers worker-impl)"
[ "$got" = '["qmd"]' ] || fail "the worker-impl entry lists $got"
got="$(servers t3-relay)"
[ "$got" = '["himmel-bus"]' ] || fail "the t3-relay entry lists $got"
shared="$(bash "$REPO/scripts/lanes/profile-settings.sh" worker-impl --mcp-config)" || fail "no server list for a terminal launch"
got="$(jq -c '.mcpServers | keys | sort' "$shared")"
[ "$got" = '["himmel-bus","qmd"]' ] || fail "the list for a terminal launch is $got"

echo "the T3 worker entry has no bus server, the relay and the terminal list keep it"
echo "EVIDENCE-CLAIM holds"
