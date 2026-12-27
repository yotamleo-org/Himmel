#!/usr/bin/env bash
# evidence: twenty asks within fifteen minutes start one health report and a refresh starts the next at once, and himmel-update restarts a memory watcher once when its script changed after it started and leaves an unchanged one alone; the doctor compares a plugin folder that many installs share once
# verify: fix
# mutate: scripts/himmel-doctor.sh::case "$compared" in *$'\n'"$path"$'\n'*) continue ;; esac
# tools: bun
# not-shown: the running station services and their processor time, which only the look after the merge shows; systemctl is a stand-in here, the tests run under Bun (https://bun.sh)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || fail "bun is not installed"
src="$PWD"
. scripts/lib/prim.sh || fail "cannot load temporary directory helper"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

bun test ./scripts/config-ui/tests/feed-background.test.ts -t "14316" || fail "the health report is started more than once in fifteen minutes"

co="$w/co"
mkdir -p "$co/scripts/lib" "$co/scripts/guardrails" "$co/scripts/station-ops" "$w/bin" "$w/home" "$w/units" || fail "cannot build fixtures"
cp "$src/scripts/himmel-update.sh" "$co/scripts/" || fail "cannot copy the updater"
cp "$src/scripts/guardrails/lib.sh" "$co/scripts/guardrails/" || fail "cannot copy the guard library"
cp "$src"/scripts/lib/*.sh "$co/scripts/lib/" || fail "cannot copy the shared libraries"
git init --quiet "$co" || fail "cannot make the checkout"
mkdir -p "$co/scripts/himmelctl/lib" "$co/scripts/config-ui" "$w/home/.config/systemd/user" || fail "cannot make watcher directories"
touch -t 202401010000 "$co/scripts/station-ops/cgroup-warden.ts" || fail "cannot make warden"
touch -t 202001010000 "$co/scripts/station-ops/cgroup-sampler.ts" "$co/scripts/himmelctl/lib/cgroup.js" \
    "$co/scripts/config-ui/station-pressure.ts" "$co/scripts/config-ui/token-file.ts" || fail "cannot make sampler and dependencies"
for u in warden sampler; do
    printf 'ExecStart=/usr/bin/env bun %s/scripts/station-ops/cgroup-%s.ts\n' "$co" "$u" > "$w/home/.config/systemd/user/himmel-cgroup-$u.service"
done
cat > "$w/bin/systemctl" <<'STUB'
#!/bin/sh
case "$2" in
    is-active) echo active ;;
    show) cat "$UNITS/$3" ;;
    try-restart) echo "$3" >> "$UNITS/calls"; echo "@$(date +%s)" > "$UNITS/$3" ;;
    *) exit 64 ;;
esac
STUB
chmod +x "$w/bin/systemctl" || fail "cannot make the systemctl stand-in"
for u in warden sampler; do echo "@1700000000" > "$w/units/himmel-cgroup-$u.service"; done
: > "$w/units/calls"

update() {
    (cd "$co" && HOME="$w/home" XDG_CONFIG_HOME="$w/home/.config" PATH="$w/bin:$PATH" UNITS="$w/units" HIMMEL_CGROUP_CONFIRM_SECS=0 HIMMEL_UPDATE_LIB=1 \
        bash -c '. scripts/himmel-update.sh; update_cgroup_watch apply') || fail "the update step failed"
}
update
[ "$(cat "$w/units/calls")" = "himmel-cgroup-warden.service" ] || fail "restarted: $(tr '\n' ' ' < "$w/units/calls"), wanted the changed watcher only"
update
[ "$(wc -l < "$w/units/calls" | tr -d ' ')" = 1 ] || fail "the watcher was restarted a second time without a change"

d="$w/doctor"
tree="$d/repo/marketplace/plugins/p1" cache="$d/cache" real_cmp="$(command -v cmp)"
mkdir -p "$tree/.claude-plugin" "$d/repo/marketplace/.claude-plugin" "$d/claude/plugins" "$d/home" "$d/proj" "$d/bin" || fail "cannot build the doctor's fixtures"
printf '{"name":"himmel","plugins":[{"name":"p1","source":"./plugins/p1"}]}\n' > "$d/repo/marketplace/.claude-plugin/marketplace.json"
printf '{"name":"p1","version":"1.0.0"}\n' > "$tree/.claude-plugin/plugin.json"
cp -R "$tree" "$cache" || fail "cannot copy the plugin"
ln -s "$src/scripts" "$d/repo/scripts" || fail "cannot link the scripts"
git init --quiet "$d/repo" || fail "cannot make the doctor's checkout"
printf '#!/bin/sh\necho x >> "%s/cmps"\nexec "%s" "$@"\n' "$d" "$real_cmp" > "$d/bin/cmp"
chmod +x "$d/bin/cmp"
jq -n --arg c "$cache" --arg p "$d/proj" '{version: 2, plugins: {"p1@himmel": [range(20) | {scope: "project", projectPath: $p, installPath: $c, version: "1.0.0"}]}}' > "$d/claude/plugins/installed_plugins.json"
out="$(CLAUDE_DIR="$d/claude" HOME="$d/home" PATH="$d/bin:$PATH" bash "$src/scripts/himmel-doctor.sh" --only C79 --no-color --root "$d/repo" 2>&1)" || fail "the doctor's check failed: $out"
case "$out" in *"20 installed @himmel plugin cache(s) match"*) ;; *) fail "the doctor did not count 20 installs: $out" ;; esac
n="$(wc -l < "$d/cmps" | tr -d ' ')"
[ "$n" = 1 ] || fail "20 installs of one folder with one file took $n file compares, wanted 1"
echo "EVIDENCE-CLAIM holds"
