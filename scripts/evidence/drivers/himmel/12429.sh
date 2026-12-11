#!/usr/bin/env bash
# evidence: the settings file written for the auditor launch profile denies Write, Edit and NotebookEdit.
# not-shown: a live claude session started with these settings refusing a Write
# not-shown: the MCP half of the auditor launch line, and every other profile
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-auditor.XXXXXX")" || { echo "setup error: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo '$ bash scripts/lanes/profile-settings.sh auditor'
file="$(HIMMEL_PROFILE_SETTINGS_DIR="$w" bash scripts/lanes/profile-settings.sh auditor)" || { echo "setup error: the auditor profile did not resolve"; exit 2; }

out="$(node -e '
const deny = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).permissions?.deny ?? [];
console.log("permissions.deny: " + JSON.stringify(deny));
console.log(["Write", "Edit", "NotebookEdit"].filter((t) => !deny.includes(t)).join(" "));
' "$file")" || { echo "setup error: the settings file could not be read"; exit 2; }

echo "${out%%$'\n'*}"
missing=""
case "$out" in *$'\n'*) missing="${out#*$'\n'}" ;; esac

if [ -z "$missing" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: permissions.deny lacks $missing"
exit 1
