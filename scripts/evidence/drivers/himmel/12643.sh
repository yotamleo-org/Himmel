#!/usr/bin/env bash
# evidence: The state-health reader still finds a writer's last_rc and skip count when the host sed is BSD (no \| alternation in a basic expression), so a failed or skipping writer is reported, not read as OK.
# not-shown: a real macOS host, the C76 test-stub seq fix (test-only), and the full himmel-doctor suites, which run on the Mac itself
set -uo pipefail
umask 077

fail() { local m="${1//$'\n'/ }"; echo "EVIDENCE-CLAIM fails: $m"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12643.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/health" "$w/hm/st"

real_sed="$(command -v sed)" || fail "no sed on PATH"
cat > "$w/bin/sed" <<EOF
#!/bin/sh
ere=0
for a in "\$@"; do case "\$a" in -*[Er]*) ere=1 ;; esac; done
if [ "\$ere" = 0 ]; then for a in "\$@"; do case "\$a" in *'\\|'*) exit 0 ;; esac; done; fi
exec "$real_sed" "\$@"
EOF
chmod +x "$w/bin/sed" || fail "cannot install the BSD sed shim"
export PATH="$w/bin:$PATH"
# shellcheck disable=SC2001 # the probe must run the PATH sed, not a bash substitution
probe="$(sed 's/a\|b/X/' <<< a)" || fail "the sed probe failed"
[ -z "$probe" ] || fail "the BSD sed shim is not the sed on PATH"

echo '{}' > "$w/hm/st/fresh.json"
printf 'fresh\tactive\t600\t3600\t~/st/fresh.json\tfresh\tw\t-\to\n' > "$w/reg.tsv"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" HOME="$w/hm"

# shellcheck disable=SC1091
. "$src/scripts/lib/state-health.sh" || fail "state-health.sh did not load"

printf '{"id":"fresh","last_rc":124,"last_ts":1,"last_ok_ts":1,"consecutive_skips":0,"note":""}\n' > "$w/health/fresh.json"
echo "== a writer whose last run exited 124"
out1="$(state_health_eval "$w/reg.tsv" "$w/health" 2>&1)"; printf "  %s\n" "${out1//$'\n'/$'\n  '}"
printf '{"id":"fresh","last_rc":0,"last_ts":1,"last_ok_ts":1,"consecutive_skips":3,"note":""}\n' > "$w/health/fresh.json"
echo "== a writer that skipped three runs in a row"
out2="$(state_health_eval "$w/reg.tsv" "$w/health" 2>&1)"; printf "  %s\n" "${out2//$'\n'/$'\n  '}"

case "$out1" in *"fresh last_rc=124"*) ;; *) fail "the failed writer was not reported: $out1" ;; esac
case "$out2" in *"fresh skipped_x3"*) ;; *) fail "the skipping writer was not reported: $out2" ;; esac
echo "EVIDENCE-CLAIM holds"
