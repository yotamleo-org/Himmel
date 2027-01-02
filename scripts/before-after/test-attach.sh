#!/usr/bin/env bash
# Promise: a recording goes on the ticket only when jira.attachProof is on, and then with the same files as the pull request.
# Layer: a flow over the real setting, with stand-ins for the programs that reach GitHub and Jira.
# Nearest test: scripts/himmelctl/test/test-wizard-config.sh sets the setting and sends nothing.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/attach-proof.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
conf="$W/home/.himmel/himmel.conf"
mkdir -p "$W/bin" "$W/home/.himmel" "$W/out/both" "$W/out/before" "$W/out/after"
echo picture > "$W/out/both/page.png.png"
echo old > "$W/out/before/output.txt"
echo new > "$W/out/after/output.txt"
echo '{"items":[{"side":"both","file":"both/page.png.png"},{"side":"before","file":"before/output.txt"},{"side":"after","file":"after/output.txt"}]}' > "$W/out/record.json"
cat > "$W/bin/before-after" <<'SH'
#!/bin/sh
echo "pr $*" >> "$(dirname "$0")/../log"
exit "$PR_RC"
SH
cat > "$W/bin/gitleaks" <<'SH'
#!/bin/sh
exit "$SCAN_RC"
SH
chmod +x "$W/bin/before-after" "$W/bin/gitleaks"
cat > "$W/jira.js" <<'JS'
const fs = require('fs');
const path = require('path');
const [, , verb, key, ...files] = process.argv;
const shown = files.map((f) => `${path.basename(f)}=${fs.readFileSync(f, 'utf8').trim()}`);
fs.appendFileSync(path.join(__dirname, 'log'), `${[verb, key, ...shown].join(' ')}\n`);
JS
fails=0
attach() {
    : > "$W/log"
    env -u JIRA_ATTACH_PROOF -u HIMMEL_CONFIG_DIR -u HIMMEL_PROFILE HOME="$W/home" PATH="$W/bin:$PATH" \
        HIMMELCTL_JIRA_CLI="$W/jira.js" PR_RC=0 SCAN_RC=0 "$@" node "$here/attach.mjs" 12 ACME-7 "$W/out" > "$W/said" 2>&1
    rc=$?
}
row() {
    if [ "$rc" = "$2" ] && [ "$(cat "$W/log")" = "$3" ]; then echo "PASS $1"; return; fi
    echo "FAIL $1 (ended with $rc)"; cat "$W/said" "$W/log"; fails=$((fails + 1))
}
on_pr="pr attach --pr 12 --out $W/out"

attach env
row "not set: the pull request only" 0 "$on_pr"
echo 'JIRA_ATTACH_PROOF=off' > "$conf"
attach env
row "off: the pull request only" 0 "$on_pr"
echo 'JIRA_ATTACH_PROOF=on' > "$conf"
attach env
row "on: the same files on the ticket, each under a name of its own" 0 "$on_pr
attach ACME-7 before-after-page.png.png=picture before-output.txt=old after-output.txt=new"
attach env PR_RC=1
row "on, but the pull request took nothing: nothing on the ticket" 1 "$on_pr"
attach env SCAN_RC=1
row "on, but the scan finds a secret: nothing on the ticket" 1 "$on_pr"
exit "$((fails > 0))"
