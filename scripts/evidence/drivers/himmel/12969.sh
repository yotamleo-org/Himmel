#!/usr/bin/env bash
# evidence: An update asks the drift guard once per tool, prints a numbered line per step off a terminal, starts the Claude CLI only for plugins that are behind, and reports one the update did not move as still behind (https://github.com/yotamleo-org/Himmel).
# verify: feature
# feature: install
# mutate: scripts/himmel-update.sh::drift_out=$(bash "$guard" --only "$name"
# not-shown: https://github.com/yotamleo-org/Himmel
set -u
cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
TMP="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE='' CLAUDE_CONFIG_DIR="$TMP/claude" HERMES_HOME="$TMP/hermes"
none="$TMP/none"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export CODEX_BIN="$none" CLAUDE_BIN="$none"
export HIMMEL_UPDATE_CLAUDE_BIN="$none"
unset "${!HIMMEL_UPDATE_CH@}" "${!HIMMEL_UPDATE_L@}" "${!HIMMEL_UPDATE_V@}"
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR" "$HIMMELCTL_CACHE_DIR"

export SCRIPT="$repo/scripts/himmel-update.sh"
. scripts/lib/himmel-update-fixtures.sh || fail "no fixtures at this ref"
make_repo_channel
co="$CHECKOUT_DIR"
mkdir -p "$co/scripts/upstreams"
cp "$repo/scripts/upstreams/apply-tool-upgrade.sh" "$co/scripts/upstreams/" || fail "no upgrader"
cat > "$co/scripts/check-plugin-drift.sh" <<'STUB'
echo "args:$*" >> "$DRIFT_ARGS"
echo "  alpha: CURRENT"
STUB
printf '{"entries":[{"name":"alpha","kind":"tag_release","mode":"probe","tracked_repo":"acme/alpha","version_command":"true","version_regex":"[0-9.]+","upgrade":{"command":["true"],"unattended":true}}]}\n' > "$TMP/registry.json"

out="$(DRIFT_ARGS="$TMP/args" DRIFT_REGISTRY="$TMP/registry.json" bash "$co/scripts/himmel-update.sh" --check --no-color 2>&1 \
    | grep -E '^\[[0-9]+/[0-9]+\] (checkout|station tools) |^ +alpha ')"
echo "drift guard calls:"
cat "$TMP/args" 2>/dev/null
printf '%s\n' "$out" | sed 's/ ([0-9]*s)$//'
[ "$(cat "$TMP/args" 2>/dev/null)" = "args:--only alpha" ] || fail "the guard was not asked for alpha alone"
case "$out" in *"[1/"*"] checkout "*) ;; *) fail "no line for the first step" ;; esac
case "$out" in *"] station tools "*) ;; *) fail "no line for the station tools step" ;; esac

set -uo pipefail

w="$(mktemp -d "${TMPDIR:?}/ev-12969.XXXXXX")" || exit 2 # prim-ok: isolated driver scratch in the evidence sandbox
trap 'rm -rf "$TMP" "$w"' EXIT
cfg="$w/state"
export HOME="$w/home" CLAUDE_CONFIG_DIR="$cfg" HIMMEL_UPDATE_CLAUDE_BIN="$w/claude" HERMES_HOME="$w/no-hermes" STUB_LOG="$w/calls.log" STUB_DIR="$w/stub"
unset CLAUDE_USER_SETTINGS
export USERPROFILE='' HIMMEL_UPDATE_LOG_DIR="$w/logs"
repo="$w/repo"
plug="$cfg/plugins"
mp="$plug/marketplaces/extmp"
mkt="$repo/marketplace"
mkdir -p "$HOME" "$plug" "$mp/.claude-plugin" "$STUB_DIR" "$repo/scripts/upstreams" "$repo/scripts/setup" "$mkt/.claude-plugin" || exit 2
git init -q --bare "$w/up.git" && git init -q "$repo" || exit 2
git -C "$repo" config user.email fixture && git -C "$repo" config user.name t || exit 2
cp scripts/himmel-update.sh "$repo/scripts/" && cp scripts/upstreams/update-marketplaces.sh "$repo/scripts/upstreams/" && cp scripts/setup/dedupe-plugin-installs.sh "$repo/scripts/setup/" || exit 2
ln -s "$PWD/scripts/lib" "$PWD/scripts/guardrails" "$PWD/scripts/t3" "$repo/scripts/" || exit 2
if [ -f scripts/machine-setup/clear-retired-harness-entries.sh ]; then
    mkdir -p "$repo/scripts/machine-setup" && cp scripts/machine-setup/clear-retired-harness-entries.sh scripts/machine-setup/clear-retired-harness-entries.mjs "$repo/scripts/machine-setup/" || exit 2
    git -C "$repo" add scripts/machine-setup || exit 2
fi
printf 'x\n' > "$repo/file.txt"
git -C "$repo" add file.txt scripts/himmel-update.sh scripts/upstreams scripts/setup && git -C "$repo" commit -q -m init || exit 2
git -C "$repo" remote add origin "$w/up.git" && git -C "$repo" push -q origin HEAD 2>/dev/null || exit 2
git -C "$repo" branch -q -u "origin/$(git -C "$repo" rev-parse --abbrev-ref HEAD)" 2>/dev/null || exit 2

sha_a="$(printf '%040d' 0 | tr 0 a)"
sha_b="$(printf '%040d' 0 | tr 0 b)"
reg='{}'
enabled='{}'
items='[]'
ext='[]'
inst="$w/inst"
add_inst() { reg="$(jq --arg k "$1" --argjson e "$2" '.[$k] = [$e]' <<<"$reg")"; enabled="$(jq --arg k "$1" '.[$k] = true' <<<"$enabled")"; }
for i in 1 2 3 4 5 6 7 8 9 10; do
    mkdir -p "$inst/v$i" "$inst/r$i" "$mp/r$i/.claude-plugin"
    ext="$(jq --arg v "v$i" --arg r "r$i" '. + [{name:$v,version:"1.0.0",source:("./" + $v)},{name:$r,source:("./" + $r)}]' <<<"$ext")"
    printf '{"name":"r%s","version":"2.0.0"}\n' "$i" > "$mp/r$i/.claude-plugin/plugin.json"
    add_inst "v$i@extmp" "{\"scope\":\"user\",\"version\":\"1.0.0\",\"installPath\":\"$inst/v$i\"}"
    add_inst "r$i@extmp" "{\"scope\":\"user\",\"version\":\"2.0.0\",\"installPath\":\"$inst/r$i\"}"
done
ext="$(jq '. + [{name:"late",version:"3.0.0",source:"./late"}]' <<<"$ext")"
mkdir -p "$inst/late"
add_inst "late@extmp" "{\"scope\":\"user\",\"version\":\"2.0.0\",\"installPath\":\"$inst/late\"}"
jq -n --argjson p "$ext" '{name:"extmp",plugins:$p}' > "$mp/.claude-plugin/marketplace.json"
for i in 1 2 3 4 5 6 7 8 9 10 11; do
    mkdir -p "$inst/s$i"
    items="$(jq --arg n "s$i" --arg s "$sha_a" '. + [{name:$n,source:{source:"url",url:"https://example.invalid/x.git",sha:$s}}]' <<<"$items")"
    add_inst "s$i@himmel" "{\"scope\":\"user\",\"version\":\"1.0.0\",\"gitCommitSha\":\"$sha_a\",\"installPath\":\"$inst/s$i\"}"
done
mkdir -p "$inst/cook" "$inst/hall"
items="$(jq --arg s "$sha_a" --arg t "$sha_b" '. + [{name:"cook",source:{source:"url",url:"https://example.invalid/c.git",sha:$s}},{name:"hall",source:{source:"url",url:"https://example.invalid/h.git",sha:$t}}]' <<<"$items")"
add_inst "cook@himmel" "{\"scope\":\"user\",\"version\":\"${sha_a:0:12}\",\"installPath\":\"$inst/cook\"}"
add_inst "hall@himmel" "{\"scope\":\"user\",\"version\":\"1.0.0\",\"gitCommitSha\":\"$sha_a\",\"installPath\":\"$inst/hall\"}"
jq -n --argjson p "$items" '{name:"himmel",plugins:$p}' > "$mkt/.claude-plugin/marketplace.json"
jq -n --argjson e "$enabled" '{enabledPlugins:$e}' > "$cfg/settings.json"
jq -n --argjson p "$reg" '{version:2,plugins:$p}' > "$plug/installed_plugins.json"
printf '3.0.0\n' > "$STUB_DIR/late@extmp"

cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "$1 $2" = "plugin update" ] && [ -f "$STUB_DIR/$3" ] || exit 0
reg="${CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json"
jq --arg k "$3" --arg v "$(cat "$STUB_DIR/$3")" '.plugins[$k] |= map(.version = $v)' "$reg" > "$reg.new" && mv "$reg.new" "$reg"
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN" || exit 2

echo "Fixture: 32 plugins current, one external plugin behind by version, one himmel plugin behind by sha, and a stub CLI that moves only the first"
out="$(bash "$repo/scripts/himmel-update.sh" 2>&1)" || true
calls="$(grep -c '^plugin update' "$STUB_LOG" || true)"
echo "Stub plugin update calls: $calls"
bad=""
[ "$calls" = 2 ] || bad="$bad calls"
grep -q 'still behind: hall@himmel' <<<"$out" || bad="$bad still-behind"
grep -qh 'OK: nothing to remove' "$HIMMEL_UPDATE_LOG_DIR"/himmel-update-*.log || bad="$bad clean-up-step"
grep -q '1 updated, 1 still behind' <<<"$out" && echo "Summary: 1 updated, 1 still behind" || bad="$bad summary"
if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
