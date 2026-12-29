#!/usr/bin/env bash
# evidence: the station pulse gives the owed-events program a time it accepts, and the status sweep asks Jira for 250 ticket keys without one oversized query
# verify: fix
# mutate: scripts/handover/chief-kit/status-sweep.sh::then jira_rows "key in ($batch) OR ($jql)"
# not-shown: a live timer run against the real Jira (https://en.wikipedia.org/wiki/Systemd); Jira and GitHub are stand-ins, and the stand-in Jira refuses more than 100 keys in one query
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export HIMMEL_SECRETS_KEYRING=off
repo="$(pwd)"
[ -f scripts/observability/station-state-pulse.sh ] || fail "no station pulse at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13806.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w"
mkdir -p "$HOME" "$w/state/cp" "$w/bucket" "$w/bin" "$w/sweepstate/workers" || fail "fixture folders"

: > "$w/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"}},"epochs":{},"v":1}\n' "$w/bucket/chief-a.md" > "$w/state/cp/chief-target.json"
printf '#!/bin/sh\nexit 0\n' > "$w/ok"
cat > "$w/owed" <<EOF
#!/usr/bin/env bash
while [ "\$#" -gt 1 ] && [ "\$1" != --now ]; do shift; done
echo '[]' | python3 -I "$repo/scripts/handover/chief-kit/owed-events.py" --bucket "$w/bucket" --now "\$2" >/dev/null
EOF
cat > "$w/git" <<'EOF'
#!/bin/sh
case "$3" in rev-parse) echo aaa ;; esac
exit 0
EOF
chmod +x "$w/ok" "$w/owed" "$w/git"

echo "1. one station pulse run, its time handed to the real owed-events program"
PULSE_STATE_DIR="$w/state" PULSE_REPO="$repo" PULSE_UNIT_DIR="$w/units" PULSE_OWED="$w/owed" PULSE_GIT="$w/git" \
    PULSE_SYNC="$w/ok" PULSE_SWEEP="$w/ok" PULSE_USAGE="$w/ok" PULSE_CHIEF_LOAD="$w/ok" PULSE_FOCUS="$w/ok" PULSE_BOARD="$w/ok" PULSE_ALERT="$w/ok" \
    HANDOVER_DIR="$w/bucket" bash scripts/observability/station-state-pulse.sh run >/dev/null 2>&1
record="$(cat "$w/state/health/owe_spool.json" 2>/dev/null)"
printf '   owed step: %s\n' "$(printf '%s' "$record" | grep -oE '"last_rc":[0-9]+')"

cat > "$w/jira.sh" <<EOF
#!/usr/bin/env bash
[ "\$1" = list ] || exit 0
n=\$(printf '%s' "\$*" | grep -oE 'ACME-[0-9]+' | wc -l)
[ "\$n" -le 100 ] || { echo "HTTP 414" >&2; exit 1; }
printf '%s' "\$*" | grep -oE 'ACME-[0-9]+' >> "$w/asked"
exit 0
EOF
cat > "$w/bin/gh" <<'EOF'
#!/bin/sh
case "$1 $2" in
    "pr list") echo '[]' ;;
    "api graphql") echo '{"data":{"repository":{"pullRequests":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}' ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$w/jira.sh" "$w/bin/gh"
for i in $(seq 7001 7250); do
    printf '{"key":"ACME-%s","state":"live","prs":{}}\n' "$i" > "$w/sweepstate/workers/ACME-$i.json"
done
: > "$w/asked"

echo "2. one status sweep over 250 live ticket keys"
export JIRA_PROJECT_KEY="ACME"
out="$(PATH="$w/bin:$PATH" TICKET_STATUS_STATE_DIR="$w/sweepstate" WORKER_SESSION_JIRA_CLI="$w/jira.sh" \
    GH_READ_ENV_ROOT="$w/home" bash scripts/handover/chief-kit/status-sweep.sh --repo acme/demo 2>&1)"
asked="$(sort -u "$w/asked" | wc -l | tr -d ' ')"
printf '%s\n' "$out" | grep '^status-sweep:'
echo "   keys asked: $asked of 250"

case "$record" in *'"last_rc":0'*) ;; *) fail "the owed-events step of the pulse did not pass" ;; esac
case "$out" in *'unknown'*) fail "the sweep reports an unknown read" ;; esac
[ "$asked" -eq 250 ] || fail "the sweep asked for $asked of 250 keys"
echo "EVIDENCE-CLAIM holds"
