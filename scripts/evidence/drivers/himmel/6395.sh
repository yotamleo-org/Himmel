#!/usr/bin/env bash
# evidence: himmelctl install --from-profile refuses a saved commitRules.ticketIdPattern the commit gate (grep -E) cannot compile and writes nothing to himmel.conf, while a valid pattern is still accepted and written.
# not-shown: the interactive Commit rules prompt, which scripts/himmelctl/test/test-wizard-commit-rules.sh covers
# not-shown: the commit gate itself (scripts/hooks/check-commit-msg.sh) and the rest of the install steps, which the stub adopt.sh skips
set -u

wizard="$PWD/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "setup: the wizard is absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
command -v grep >/dev/null 2>&1 || { echo "setup: grep is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-6395.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cd "$w" || { echo "setup: no scratch directory"; exit 2; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fixture="$w/fixture"
mkdir -p "$fixture/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' >"$fixture/scripts/adopt.sh"
cp "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"
chmod +x "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"

apply() {
    local home="$1" pattern="$2" prof
    mkdir -p "$home"
    prof="$w/profile-${home##*/}.json"
    printf '{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable","commitRules":{"tracker":"jira","ticketIdRequired":true,"ticketIdPattern":"%s"}}\n' "$pattern" >"$prof"
    export HIMMEL_LUNA_CONFIG_PATH="$home/cfg/config.json" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        HIMMEL_CONFIG_DIR="$home/cfg" HIMMEL_CONFIG_AUDIT_DIR="$w/audit" HIMMEL_CONFIG_AUDIT_ENV_FILE="$w/no-audit-env"
    HOME="$home" HIMMELCTL_CACHE_DIR="$home.cache" \
        HIMMEL_USER_SCOPE_INSTALL=1 HIMMELCTL_INTERACTIVE=0 HIMMELCTL_REPO_ROOT="$fixture" HIMMELCTL_BASH=bash HIMMELCTL_BIN_DIR="$home/bin" \
        node "$wizard" install --from-profile "$prof" </dev/null 2>&1
}

bad=""

echo "1. a pattern the commit gate cannot compile"
apply "$w/h1" '[' >/dev/null
rc=$?
echo "   exit $rc (want non-zero)"
[ "$rc" -ne 0 ] || bad="$bad [the broken pattern was accepted]"
conf1="$(find "$w/h1" -name himmel.conf -type f -not -path "*/state/*" 2>/dev/null | head -n 1)"
if [ -n "$conf1" ] && grep -q '^TICKET_ID_PATTERN=' "$conf1"; then
    echo "   himmel.conf carries the broken pattern"
    bad="$bad [the broken pattern reached himmel.conf]"
else
    echo "   himmel.conf carries no TICKET_ID_PATTERN"
fi

echo "2. a valid pattern"
apply "$w/h2" '^ABC-[0-9]+$' >/dev/null
rc=$?
echo "   exit $rc (want 0)"
[ "$rc" -eq 0 ] || bad="$bad [the valid pattern was refused]"
conf2="$(find "$w/h2" -name himmel.conf -type f -not -path "*/state/*" 2>/dev/null | head -n 1)"
if [ -n "$conf2" ] && grep -q '^TICKET_ID_PATTERN=\^ABC-\[0-9\]+\$$' "$conf2"; then
    echo "   himmel.conf carries the valid pattern"
else
    echo "   himmel.conf lacks the valid pattern"
    bad="$bad [the valid pattern was not written]"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
