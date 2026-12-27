#!/usr/bin/env bash
# evidence: the tick's background-run wrapper records each failed run's exit code and last line, and its reporter warns of each one once
# verify: fix
# mutate: scripts/handover/chief-kit/tick.sh::printf '%s %s\n' "$rc" "$last" >"$base.failing.$$"
# not-shown: a whole tick and its launch lines (https://man7.org/linux/man-pages/man1/setsid.1.html), the waiter, and the three status calls' lines
set -u

work="$(mktemp -d "${TMPDIR:?}/ev-9591.XXXXXX")" || exit 1 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
sed -n '/^tick_bg_run() {/,/^tick_now_s() {/p' scripts/handover/chief-kit/tick.sh | sed '$d' > "$work/defs.sh"
# shellcheck disable=SC1091
. "$work/defs.sh"
if ! command -v tick_bg_warn >/dev/null; then
    echo "EVIDENCE-CLAIM fails: the tick has no record of a background run"
    exit 1
fi

stem="$work/tick-rm-run"
echo "older line" > "$stem.log"
bash -c "${tick_bg_sh:-exit 0}" _ "$stem" sh -c 'echo boom; exit 3' >> "$stem.log" 2>&1
bash -c "${tick_bg_sh:-exit 0}" _ "$stem" sh -c 'echo bang; exit 4' >> "$stem.log" 2>&1
first="$(tick_bg_warn 'release rm-run' "$stem")"
second="$(tick_bg_warn 'release rm-run' "$stem")"
bash -c "${tick_bg_sh:-exit 0}" _ "$stem" sh -c 'echo fine' >> "$stem.log" 2>&1
third="$(tick_bg_warn 'release rm-run' "$stem")"
if [ "$(printf '%s\n' "$first" | grep -c '^WARN ')" = 2 ] \
    && [ "$(printf '%s\n' "$first" | grep -c '^WARN release rm-run failed: exit 3: boom (log: ')" = 1 ] \
    && [ "$(printf '%s\n' "$first" | grep -c '^WARN release rm-run failed: exit 4: bang (log: ')" = 1 ] \
    && [ -z "$second$third" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the two failed runs were not each warned of exactly once"
exit 1
