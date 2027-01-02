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

step_failed() {
    sed -nE '/\//d; /[0-9]{5}/d; /^[[:space:]]*(error:|failed:|FAIL |WARN )/p' "$w/step.log"
    fail "$1"
}

mkdir "$w/feed" || fail "cannot make the feed fixture"
HOME="$w/feed" bun -e '
import { startServer } from "./scripts/config-ui/server.ts";
import { readFileSync } from "node:fs";
const token = "t".repeat(64), count = process.env.HOME + "/runs";
let t = 1_000_000;
const s = startServer({ port: 0, token, now: () => t, onIdle: () => {}, env: {
    HOME: process.env.HOME, PATH: process.env.PATH, NODE_ENV: "test",
    CONFIG_UI_HIMMELCTL: process.cwd() + "/scripts/config-ui/tests/stub-himmelctl.js", STUB_FEED_COUNT: count,
} });
async function get(query = "") {
    const r = await fetch("http://127.0.0.1:" + s.port + "/api/feed" + query, { headers: { "X-Himmel-Token": token } });
    if (r.status !== 200) throw Error("feed HTTP " + r.status);
    return (await r.json()).stubRun;
}
try {
    for (let i = 0; i < 20; i++) {
        const n = await get();
        if (n !== 1) throw Error("request " + (i + 1) + " got report " + n);
        t += 47_000;
    }
    await Bun.sleep(500);
    const runs = readFileSync(count, "utf8").trim().split("\n").length;
    if (runs !== 1) throw Error("started " + runs + " reports");
    if (await get("?refresh=1") !== 2) throw Error("refresh did not return report 2");
} finally { s.stop(); }
' > "$w/step.log" 2>&1 || step_failed "the health report did not honor the cache or refresh"
echo "Twenty requests shared one health report. Refresh started the next."

co="$w/co"
mkdir -p "$co/scripts/lib" "$co/scripts/guardrails" "$co/scripts/station-ops" "$w/bin" "$w/home" "$w/units" || fail "cannot build fixtures"
cp "$src/scripts/himmel-update.sh" "$co/scripts/" || fail "cannot copy the updater"
cp "$src/scripts/guardrails/lib.sh" "$co/scripts/guardrails/" || fail "cannot copy the guard library"
cp "$src"/scripts/lib/*.sh "$co/scripts/lib/" || fail "cannot copy the shared libraries"
git init --quiet "$co" || fail "cannot make the checkout"
mkdir -p "$co/scripts/handover/chief-kit" "$co/scripts/himmelctl/lib" "$co/scripts/config-ui/agui" "$w/xdg/systemd/user" || fail "cannot make watcher directories"
touch -t 202401010000 "$co/scripts/station-ops/cgroup-warden.ts" || fail "cannot make warden"
touch -t 202001010000 "$co/scripts/station-ops/cgroup-sampler.ts" "$co/scripts/himmelctl/lib/cgroup.js" \
    "$co/scripts/handover/chief-kit/redact.mjs" \
    "$co/scripts/config-ui/station-pressure.ts" "$co/scripts/config-ui/token-file.ts" \
    "$co/scripts/config-ui/agui/fleet.ts" || fail "cannot make sampler and dependencies"
for u in warden sampler; do
    printf 'ExecStart=/usr/bin/env bun %s/scripts/station-ops/cgroup-%s.ts\n' "$co" "$u" > "$w/xdg/systemd/user/himmel-cgroup-$u.service"
done
cat > "$w/bin/busctl" <<'STUB'
#!/bin/sh
cd "$UNITS" || exit 1
case "$4" in
    *_2dwarden_2eservice) cat himmel-cgroup-warden.service ;;
    *_2dsampler_2eservice) cat himmel-cgroup-sampler.service ;;
    *) exit 64 ;;
esac
STUB
cat > "$w/bin/systemctl" <<'STUB'
#!/bin/sh
case "$2" in
    is-active) echo active ;;
    show) cd "$XDG_CONFIG_HOME" && sed 's/^ExecStart=/{ argv[]=/;s/$/ ; }/' "systemd/user/$3" ;;
    try-restart) echo "$3" >> "$UNITS/calls"; echo "t $(date +%s%6N)" > "$UNITS/$3" ;;
    *) exit 64 ;;
esac
STUB
chmod +x "$w/bin/systemctl" "$w/bin/busctl" || fail "cannot make the service manager stand-ins"
for u in warden sampler; do echo "t 1700000000000000" > "$w/units/himmel-cgroup-$u.service"; done
: > "$w/units/calls"

update() {
    (cd "$co" && HOME="$w/home" XDG_CONFIG_HOME="$w/xdg" PATH="$w/bin:$PATH" UNITS="$w/units" HIMMEL_CGROUP_CONFIRM_SECS=0 HIMMEL_UPDATE_LIB=1 \
        bash -c '. scripts/himmel-update.sh; update_cgroup_watch apply') > "$w/step.log" 2>&1 || step_failed "the update step failed"
}
update
[ "$(cat "$w/units/calls")" = "himmel-cgroup-warden.service" ] || step_failed "expected only the changed watcher to restart"
update
[ "$(wc -l < "$w/units/calls" | tr -d ' ')" = 1 ] || step_failed "the watcher was restarted a second time without a change"
echo "Only the changed watcher restarted. A second update left it running."

d="$w/doctor"
tree="$d/repo/marketplace/plugins/p1" cache="$d/cache" real_git="$(command -v git)"
mkdir -p "$tree/.claude-plugin" "$d/repo/marketplace/.claude-plugin" "$d/claude/plugins" "$d/home" "$d/proj" "$d/bin" || fail "cannot build the doctor's fixtures"
printf '{"name":"himmel","plugins":[{"name":"p1","source":"./plugins/p1"}]}\n' > "$d/repo/marketplace/.claude-plugin/marketplace.json"
printf '{"name":"p1","version":"1.0.0"}\n' > "$tree/.claude-plugin/plugin.json"
cp -R "$tree" "$cache" || fail "cannot copy the plugin"
ln -s "$src/scripts" "$d/repo/scripts" || fail "cannot link the scripts"
git init --quiet "$d/repo" || fail "cannot make the doctor's checkout"
cat > "$d/bin/git" <<STUB
#!/bin/sh
[ "\$1" != hash-object ] || echo x >> "$d/sums"
exec "$real_git" "\$@"
STUB
chmod +x "$d/bin/git"
jq -n --arg c "$cache" --arg p "$d/proj" '{version: 2, plugins: {"p1@himmel": [range(20) | {scope: "project", projectPath: $p, installPath: $c, version: "1.0.0"}]}}' > "$d/claude/plugins/installed_plugins.json"
CLAUDE_DIR="$d/claude" HOME="$d/home" PATH="$d/bin:$PATH" bash "$src/scripts/himmel-doctor.sh" --only C79 --no-color --root "$d/repo" > "$w/step.log" 2>&1 || step_failed "the doctor's check failed"
grep -Fq "20 installed @himmel plugin cache(s) match" "$w/step.log" || step_failed "the doctor did not count 20 installs"
n="$(wc -l < "$d/sums" | tr -d ' ')"
[ "$n" = 2 ] || fail "20 installs of one folder had their files read $n times, wanted 2: once the checkout's, once the installed ones"
echo "The doctor counted 20 installs and compared the shared folder once."
echo "EVIDENCE-CLAIM holds"
