#!/usr/bin/env bash
# evidence: On macOS the installer lints the generated launchd plist, bootstraps the flow exporter agent and kickstarts it, so the exporter is running after install; a plist that fails the lint stops the install before launchctl is called.
# not-shown: a real launchctl print of the agent and a live 9877 /healthz answer on the macOS station, which need the operator's Mac
# mutate: scripts/observability/install-stack.sh::launchctl kickstart -k "gui/$UID_N/$NAME" || die "launchctl kickstart failed"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/observability/install-stack.sh ] || fail "no installer at this ref"

tmp="$(mktemp -d "${TMPDIR:?}/ev-launchd.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
bin="$tmp/bin"; home="$tmp/home"; log="$tmp/calls.log"
mkdir -p "$bin" "$home"; : > "$log"
printf '#!/bin/sh\necho Darwin\n' > "$bin/uname"
printf '#!/bin/sh\necho "launchctl $*" >> "%s"\n' "$log" > "$bin/launchctl"
printf '#!/bin/sh\necho "plutil $*" >> "%s"\n' "$log" > "$bin/plutil"
printf '#!/bin/sh\nexit 0\n' > "$bin/sleep"
printf '#!/bin/sh\nexit 0\n' > "$bin/bun"
printf '#!/bin/sh\nprintf 200\n' > "$bin/curl"
chmod +x "$bin"/*

run_install() {
    env -u XDG_CONFIG_HOME HOME="$home" PATH="$bin:/usr/bin:/bin" bash scripts/observability/install-stack.sh install 2>&1
}

echo "1. forced-Darwin install with stub launchctl and plutil"
out="$(run_install)"; rc=$?
echo "   exit $rc"
calls="$(cat "$log")"
printf '%s\n' "${calls//$home\/Library\/LaunchAgents\/himmel-flow-exporter.plist/<plist>}" | sed -e 's#gui/[0-9]*/himmel-flow-exporter#<agent>#' -e 's/^/   /'
[ "$rc" -eq 0 ] || fail "the install did not succeed: $out"
case "$calls" in *"plutil -lint $home/Library/LaunchAgents/"*) ;; *) fail "the plist was not linted" ;; esac
case "$calls" in *"launchctl bootstrap gui/"*) ;; *) fail "the agent was not bootstrapped" ;; esac # t13b-ok: assertion on a stub launchctl log
case "$calls" in *"launchctl kickstart -k gui/"*"/himmel-flow-exporter"*) ;; *) fail "the agent was not kickstarted" ;; esac

echo "2. a plist failing the lint stops the install before bootstrap"
printf '#!/bin/sh\nexit 1\n' > "$bin/plutil"
: > "$log"
run_install >/dev/null; rc=$?
echo "   exit $rc"
[ "$rc" -ne 0 ] || fail "a bad plist still installed"
! grep -q 'launchctl bootstrap' "$log" || fail "launchctl ran after a failed lint" # t13b-ok: assertion on a stub launchctl log
echo "EVIDENCE-CLAIM holds"
