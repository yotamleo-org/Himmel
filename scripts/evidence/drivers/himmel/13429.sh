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

mkdir -p "$W/home" "$W/tmp" "$W/repo/scripts/himmelctl"
export HOME="$W/home" HIMMEL_TMP_ROOT="$W/tmp" T3_PI_PROFILES='worker-impl,t3-relay'
R="$W/repo"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do cp -R "$REPO/scripts/$d" "$R/scripts/$d" || fail "no copy of scripts/$d"; done
cp "$REPO/scripts/chokepoints.json" "$R/scripts/chokepoints.json" || fail "no copy of chokepoints.json"
for f in "$REPO"/marketplace/plugins/*/.mcp.json; do p="${f%/.mcp.json}"; p="${p##*/}"; mkdir -p "$R/marketplace/plugins/$p" || fail "no folder for $p"; cp "$f" "$R/marketplace/plugins/$p/.mcp.json" || fail "no copy of $f"; done
printf '#!/usr/bin/env bash\nexit 0\n' > "$R/scripts/t3/antigravity-profiles.sh"
cp "$R/scripts/t3/antigravity-profiles.sh" "$R/scripts/codex/codex-profiles.sh"
git -C "$R" init -q || fail "no fixture checkout"
printf '{"providerInstances":{}}\n' > "$W/settings.json"
bash "$R/scripts/t3/provider-instances.sh" --apply --settings-file "$W/settings.json" > "$W/out" 2>&1 \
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
shared="$(bash "$R/scripts/lanes/profile-settings.sh" worker-impl --mcp-config)" || fail "no server list for a terminal launch"
got="$(jq -c '.mcpServers | keys | sort' "$shared")"
[ "$got" = '["himmel-bus","qmd"]' ] || fail "the list for a terminal launch is $got"

echo "the T3 worker entry has no bus server, the relay and the terminal list keep it"
echo "EVIDENCE-CLAIM holds"
