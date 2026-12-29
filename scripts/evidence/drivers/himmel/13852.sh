#!/usr/bin/env bash
# evidence: with a dollar sequence in the home folder name, the profile capture still finds the Telegram settings file named with a tilde.
# verify: fix
# mutate: scripts/install/capture-operator-profile.mjs::envFile = envFile.replace(
# not-shown: a real operator profile or a live bridge. A made-up folder and token stand in.
set -u
cd "${EVIDENCE_REPO:-.}" || exit 2

capture=scripts/install/capture-operator-profile.mjs
[ -f "$capture" ] || { echo "setup: the capture program is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13852.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

user="$w/"'user-$&'
mkdir -p "$user" "$w/config" "$w/bin" || { echo "setup: no fixture folders"; exit 2; }
printf 'TELEGRAM_BOT_TOKEN=fake\n' >"$user/bridge.conf"
printf '#!/bin/sh\nexit 0\n' >"$w/bin/crontab"
chmod +x "$w/bin/crontab"

git init -q --bare "$w/repo.git" || { echo "setup: no fixture repository"; exit 2; }

tilde=\~/bridge.conf
out="$(GIT_DIR="$w/repo.git" GIT_WORK_TREE="$PWD" HOME="$user" USERPROFILE="$user" CLAUDE_CONFIG_DIR="$w/config" TELEGRAM_ENV="$tilde" PATH="$w/bin:$PATH" node "$capture" --json)" ||
    { echo "setup: the capture ended with an error"; exit 2; }
enabled="$(printf '%s' "$out" | node -e 'console.log(JSON.parse(require("fs").readFileSync(0, "utf8")).profile.bridge.enabled)')"
echo "bridge.enabled reads: ${enabled:-nothing}"

[ "$enabled" = true ] || { echo "EVIDENCE-CLAIM fails: the settings file was not found"; exit 1; }
echo "EVIDENCE-CLAIM holds"
