#!/usr/bin/env bash
# evidence: on darwin, bridge-health reads present for a running cwd-relative 'bun poller.ts' LaunchAgent poller and absent once it is stopped.
# not-shown: a real macOS host, launchd, pgrep, ps and lsof (recording stubs answer for them)
# not-shown: Linux systemd and non-systemd detection, and foreign-checkout and nested-worktree exclusion (test-wizard-probes.sh)
set -u

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-bh.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/project" "$w/bin" "$w/home" || { echo "EVIDENCE-CLAIM fails: no scratch tree"; exit 1; }
printf 'BRIDGE_ID=fixture\n' > "$w/project/bridge.conf"
printf '{"allowFrom": ["111"]}\n' > "$w/project/access.json"

stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$w/bin/$1" && chmod +x "$w/bin/$1"; }
stub bun 'echo "ok:testbot"'
stub systemctl 'exit 1'
stub ps 'echo "bun poller.ts"'
# shellcheck disable=SC2016 # expands inside the stub
stub lsof 'echo "n$EV_CWD"'
# shellcheck disable=SC2016 # expands inside the stub
stub pgrep '[ "$EV_RUNNING" = 1 ] || exit 1
[[ "bun poller.ts" =~ ${2:?} ]] || exit 1
echo 9201'

probe() {
    HOME="$w/home" HIMMEL_LUNA_CONFIG_PATH="$w/home/config.json" PATH="$w/bin:$PATH" EV_RUNNING="$1" EV_CWD="$repo/scripts/telegram" \
        EV_REPO="$repo" EV_TARGET="$w/project" EV_PROC="$w/no-proc" node -e '
const path = require("path");
const root = process.env.EV_REPO;
const { runProbe } = require(path.join(root, "scripts/himmelctl/lib/probes.js"));
const ctx = { repoRoot: root, targetPath: process.env.EV_TARGET, scope: "project", platform: "darwin", procRoot: process.env.EV_PROC, env: process.env };
const r = runProbe({ id: "bridge-health", probe: { type: "bridge-health", envFile: "bridge.conf", tokenKey: "BRIDGE_ID", accessFile: "access.json", apiModule: "scripts/telegram/telegram-api.ts" } }, ctx);
console.log(r.actual + " " + r.detail);
'
}

running="$(probe 1)"
echo "poller running: ${running//"$w"/<scratch>}"
stopped="$(probe 0)"
echo "poller stopped: ${stopped//"$w"/<scratch>}"

bad=""
case "$running" in "present "*) ;; *) bad="$bad running-not-present" ;; esac
case "$stopped" in "absent "*"0 poller"*) ;; *) bad="$bad stopped-not-absent" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
