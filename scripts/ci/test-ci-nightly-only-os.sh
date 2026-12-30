#!/usr/bin/env bash
# scripts/ci/test-ci-nightly-only-os.sh -- the full run of ci.yml is ubuntu only,
# runs every suite, and no failure in it is swallowed or loses its logs.
#
# Pure text + evaluated-expression assertions over the workflow file (comments
# stripped, so a comment cannot satisfy a policy check). No network, no PyYAML.
#
# Usage: bash scripts/ci/test-ci-nightly-only-os.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

stripped="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$CI_YML")"

dispatch="$(awk '/^  workflow_dispatch:/ {f=1; next} f && /^  [a-z_]+:/ {f=0} f' <<< "$stripped")"
if [ "$(sed -n '/^    inputs:/,$ s/^      \([a-z_]*\):.*/\1/p' <<< "$dispatch")" = store ]; then
  ok "workflow_dispatch has the one input store"
else
  bad "workflow_dispatch has other inputs than store"
fi
if grep 'inputs\.' <<< "$stripped" | grep -qv 'SUITE_STORE: [$]{{ inputs.store }}'; then
  bad "ci.yml reads another inputs.* value than store"
else
  ok "ci.yml reads no inputs.* value but store"
fi

job_block() { awk -v j="$1" '$0 == "  " j ":" {f=1; next} f && /^  [a-zA-Z_-]+:/ {f=0} f' <<< "$stripped"; }

if grep -qiE 'windows|WINDOWS_NIGHTLY' <<< "$stripped"; then
  bad "ci.yml still runs or reads Windows: $(grep -iE -m1 'windows|WINDOWS_NIGHTLY' <<< "$stripped")"
else
  ok "no Windows worker, WINDOWS_NIGHTLY switch or windows-nightly-issue step in the executable part of ci.yml"
fi
for job in shell-unit-shard bun-suites; do
  if grep -qE '^        os: \[ubuntu-latest\]$' <<< "$(job_block "$job")"; then
    ok "$job: matrix os is ubuntu-latest only"
  else
    bad "$job: matrix os is not the single ubuntu-latest entry"
  fi
done

tier="$(job_block shell-unit-shard | sed -n 's/^[[:space:]]*SUITE_TIER_MODE:[[:space:]]*//p')"
agg_tier="$(job_block shell-unit | sed -n 's/^[[:space:]]*SUITE_TIER_MODE:[[:space:]]*//p')"
case "$tier" in
  "\${{ github.event_name == 'pull_request' && 'impacted' || 'all' }}")
    ok "SUITE_TIER_MODE is 'impacted' on a pull_request, 'all' on every other run" ;;
  *) bad "SUITE_TIER_MODE expression is not 'impacted' on a PR and 'all' elsewhere; got '$tier'" ;;
esac
if [ "$agg_tier" = "$tier" ]; then ok "the aggregator's SUITE_TIER_MODE matches the shards'"
else bad "the aggregator's SUITE_TIER_MODE '$agg_tier' differs from the shards' '$tier'"; fi

if grep -qi 'macos' <<< "$stripped"; then
  bad "ci.yml still runs or reads a macOS job: $(grep -i -m1 'macos' <<< "$stripped")"
else
  ok "no macOS job or macOS health step remains in the executable part of ci.yml"
fi

for job in shell-unit-shard bun-suites; do
  if grep -q 'continue-on-error' <<< "$(job_block "$job")"; then
    bad "$job: still carries continue-on-error"
  else
    ok "$job: no continue-on-error (ubuntu is the only worker)"
  fi
done

blk="$(job_block shell-unit-shard)"
if grep -Eq "^        if: failure\(\) \|\| cancelled\(\)$" <<< "$(awk '/name: Upload failed-suite logs/ {f=1; next} f {print; exit}' <<< "$blk")"; then
  ok "shell-unit-shard: failed-suite logs upload on failure() || cancelled()"
else
  bad "shell-unit-shard: failed-suite logs upload does not cover a cancelled (timed-out) shard"
fi
step="$(awk '/^      - name: Install \+ enable at\/atd/ {f=1; print; next} f && /^      - / {f=0} f' <<< "$blk")"
if grep -Eq '^        timeout-minutes: [0-9]+$' <<< "$step"; then
  ok "shell-unit-shard: at/atd install step has its own timeout-minutes"
else
  bad "shell-unit-shard: at/atd install step has no step-level timeout-minutes"
fi
HELPER_SH="$ROOT/.github/scripts/apt-install.sh"
if grep -Eq '^ +bash \.github/scripts/apt-install\.sh at bubblewrap socat$' <<< "$step" \
   && ! grep -q 'apt-get ' <<< "$step"; then
  ok "shell-unit-shard: at/atd install goes through apt-install.sh (at bubblewrap socat)"
else
  bad "shell-unit-shard: at/atd install does not call apt-install.sh for at bubblewrap socat"
fi
if grep -Eq '\|\|[[:space:]]*true[[:space:]]*$' <<< "$(grep -E 'atd' <<< "$step" | grep -v '^ *#')"; then
  bad "shell-unit-shard: at/atd start swallows a failure with || true"
else
  ok "shell-unit-shard: at/atd start is not swallowed with || true"
fi
if grep -Eq '^ +(sudo )?systemctl is-active --quiet atd \|\| \{ echo "[^"]+" >&2; exit 1; \}$' <<< "$step"; then
  ok "shell-unit-shard: at/atd step ends in an is-active check that exits 1"
else
  bad "shell-unit-shard: at/atd step has no 'systemctl is-active --quiet atd || { echo ...; exit 1; }' check"
fi
# shellcheck disable=SC2016  # the patterns match helper source text literally
if [ ! -f "$HELPER_SH" ]; then
  bad "shell-unit-shard: apt-install.sh helper missing"
else
  if grep -Fq 'apt() { $SUDO timeout -k 10 "$1" "$APT_GET"' "$HELPER_SH" \
     && [ "$(grep -c '"\$APT_GET"' "$HELPER_SH")" -eq 1 ] \
     && [ "$(grep -c 'DPkg::Lock::Timeout=' "$HELPER_SH")" -ge 2 ]; then
    ok "shell-unit-shard: every helper apt call is timeout-bounded and carries DPkg::Lock::Timeout"
  else
    bad "shell-unit-shard: helper has an unbounded apt call or lacks DPkg::Lock::Timeout"
  fi
  plain_ln="$(grep -n 'apt "\$T_PLAIN" install' "$HELPER_SH" | head -1 | cut -d: -f1)"
  upd_ln="$(grep -n 'apt "\$T_ALT" update' "$HELPER_SH" | head -1 | cut -d: -f1)"
  alt_ln="$(grep -n 'apt "\$T_ALT" install' "$HELPER_SH" | head -1 | cut -d: -f1)"
  if [ -n "$plain_ln" ] && [ -n "$upd_ln" ] && [ -n "$alt_ln" ] \
     && [ "$plain_ln" -lt "$upd_ln" ] && [ "$upd_ln" -lt "$alt_ln" ]; then
    ok "shell-unit-shard: helper tries plain install first, then update, then the retry install"
  else
    bad "shell-unit-shard: helper order is not plain install, update, retry install"
  fi
  t_c="$(sed -n 's/^T_CACHED="${APT_T_CACHED:-\([0-9]*\)}"$/\1/p' "$HELPER_SH")"
  t_p="$(sed -n 's/^T_PLAIN="${APT_T_PLAIN:-\([0-9]*\)}"$/\1/p' "$HELPER_SH")"
  t_a="$(sed -n 's/^T_ALT="${APT_T_ALT:-\([0-9]*\)}"$/\1/p' "$HELPER_SH")"
  apt_sum=$(( ${t_c:-0} + ${t_p:-0} + 2 * ${t_a:-0} ))
  cap_min="$(grep -Eo '^        timeout-minutes: [0-9]+$' <<< "$step" | grep -Eo '[0-9]+$')"
  if [ -n "$cap_min" ] && [ "$apt_sum" -gt 0 ] && [ "$apt_sum" -le $((cap_min * 60)) ]; then
    ok "shell-unit-shard: at/atd install worst-case apt time (${apt_sum}s) fits the step cap (${cap_min}m)"
  else
    bad "shell-unit-shard: at/atd install worst-case apt time (${apt_sum}s) exceeds the step cap (${cap_min:-none}m)"
  fi
fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
