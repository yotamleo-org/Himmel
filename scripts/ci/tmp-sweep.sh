#!/usr/bin/env bash
# tmp-sweep.sh — sweep himmel's own leftover fixture trees out of %TEMP%.
#
# WHY. Git-Bash /tmp on the OVERLORD8 suite box reached ~149,600
# top-level entries; `ls /tmp | wc -l` alone took >120s and every suite that
# calls mktemp paid for it. The litter is ours: suites and probes that crashed
# or were killed by run-shell-tests.sh's watchdog never ran their cleanup, and
# a reboot does NOT clear %TEMP% on Windows.
#
# DRY-RUN BY DEFAULT. `--apply` is the only thing that deletes.
#
# WHAT IT TOUCHES. Only TOP-LEVEL entries of the temp root whose name starts
# with one of the PREFIXES below, and only entries older than --older-than
# hours (default 6 — comfortably longer than the slowest suite). Symlinks are
# never followed and never removed. Nothing outside the temp root is reachable:
# the root must itself look like a temp dir (see the guard below).
#
# THE PREFIX LIST IS DERIVED, NOT GUESSED. Every entry traces to a mktemp /
# mkdtempSync template in this repo. Re-derive it after adding a new fixture
# family with:
#
#   grep -rhoE "mkdtempSync\(join\([A-Za-z_.()]+, *[\"'][^\"']+[\"']" scripts/ \
#     | grep -oE "[\"'][^\"']+[\"']$" | tr -d "\"'" | sort -u
#   grep -rn mktemp scripts/ --include=*.sh
#
# and cross-check against what is actually accumulating:
#
#   find "$TMPDIR" -maxdepth 1 -printf '%f\n' | sed -E 's/^([A-Za-z][A-Za-z0-9]*).*/\1/' \
#     | sort | uniq -c | sort -rn | head -40
#
# Deliberately NOT listed (they are on the box in volume but are not ours):
# pip-*, dd_setup_*, scoped_dir*, vscode-*, chrome_url_fetcher_*,
# msedge_url_fetcher_*, and bare session scratch (h1077-, leg4-, panel-) that
# no script in this repo creates.
#
# Usage:
#   bash scripts/ci/tmp-sweep.sh [--apply] [--older-than <hours>] [--root <dir>]
#                                [--bytes] [--include-bare-mktemp]
#
# Exit codes:
#   0 — swept (or reported, in dry-run)
#   2 — usage error, or the temp root does not look like a temp dir
#   3 — --apply ran but left matched entries behind (deletion shortfall; the
#       count of survivors is on stderr). Dry-run never returns this.
set -uo pipefail

APPLY=0
BYTES=0
BARE_MKTEMP=0
HOURS=6
ROOT=""

usage() {
    cat >&2 <<'EOF'
Usage: tmp-sweep.sh [--apply] [--older-than <hours>] [--root <dir>] [--bytes]

  --apply              delete the matched entries (default: report only)
  --older-than <h>     age floor in hours, positive integer (default: 6)
  --root <dir>         temp root to sweep (default: $TMPDIR, $TEMP, or /tmp)
  --bytes              also report reclaimable size (slow: walks every match)
  --include-bare-mktemp
                       also sweep bare `tmp.XXXXXX` entries. These come from
                       coreutils mktemp's DEFAULT template, so they are not
                       exclusively ours — opt in only on a box whose temp root
                       you own.
EOF
    exit "${1:-2}"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --apply) APPLY=1; shift ;;
        --bytes) BYTES=1; shift ;;
        --include-bare-mktemp) BARE_MKTEMP=1; shift ;;
        --older-than) [ $# -ge 2 ] || usage; HOURS="$2"; shift 2 ;;
        --root) [ $# -ge 2 ] || usage; ROOT="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) echo "tmp-sweep: unknown argument: $1" >&2; usage ;;
    esac
done

case "$HOURS" in
    ''|*[!0-9]*) echo "tmp-sweep: --older-than must be a positive integer, got: $HOURS" >&2; usage ;;
esac
[ "$HOURS" -ge 1 ] || { echo "tmp-sweep: --older-than must be >= 1" >&2; usage; }

[ -n "$ROOT" ] || ROOT="${TMPDIR:-${TEMP:-/tmp}}"
ROOT="${ROOT%/}"
[ -d "$ROOT" ] || { echo "tmp-sweep: not a directory: $ROOT" >&2; exit 2; }

ROOT=$(cd "$ROOT" 2>/dev/null && pwd -P) \
    || { echo "tmp-sweep: cannot resolve root: $ROOT" >&2; exit 2; }
ROOT="${ROOT%/}"

_root_ok=0
disk_root_physical() {
    local lib r
    lib="$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/himmel-tmp.sh"
    [ -r "$lib" ] || return 0
    # shellcheck source=../lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    . "$lib" || return 0
    r="$(himmel_tmp_root)" || return 0
    [ -d "$r" ] || return 0
    (cd "$r" && pwd -P)
}
HIMMEL_ROOT="$(disk_root_physical)"
for _cand in "${TMPDIR:-}" "${TEMP:-}" "${TMP:-}" /tmp /var/tmp "$HIMMEL_ROOT"; do
    [ -n "$_cand" ] || continue
    _c=$(cd "$_cand" 2>/dev/null && pwd -P) || continue
    _c="${_c%/}"
    [ -n "$_c" ] || continue
    case "$ROOT" in "$_c"|"$_c"/*) _root_ok=1; break ;; esac
done
if [ "$_root_ok" -ne 1 ]; then
    echo "tmp-sweep: refusing to sweep \"$ROOT\" — not under this machine's temp root (\$TMPDIR/\$TEMP/\$TMP, /tmp, /var/tmp, the disk temp root)" >&2
    exit 2
fi

PREFIXES='
att-
bench-aggregate-cli-
bench-bank-breach-
bench-bank-snapshot-cli-
bench-dispatch-luna-
bench-materialize-
bench-report-cli-
bench-run-batch-
bench-run-manifest-
bench-verify-common-
bridgecfg-
capguard-
cfp-
codex-bank-cache-cli-
codex-bank-probe-ok-
codex-bank-probe-to-
cr-available-test.
cr-floor-
cr-floored-repo-
cr-no-floor-
cr-panel-avail.
critic-err.
critic-pack.
critic-panel-
critic-panel.
critic-test.
critics-merged.
cx-
cxc-
cxshared-
fleet-barehome-
fleet-codex-
fleet-degrade-
fleet-doc-
fleet-esc-
fleet-events-
fleet-glm-
fleet-hermes-
fleet-home-
fleet-ledger-
fleet-page-
gblock-
glm-
glmgit-
glmmain-
glmmain2-
glmshared-
graphify-bin.
graphify-bin-sete.
graphify-refresh-lock
graphify-seed-config.
graphmap-cadence.
gskip-
himmel-
himmelctl-
jira-attach-
jira-nudge-payload.
lane-bank-
lane-output-
lanes-bin-
lanes-ctx-
lanes-dormant-
lanes-empty-
lanes-hermes-
lanes-malformed-
lanes-profile-
lanes-repo-
lanes-shim-
luna-brain-sweep-
luna-ingest-
luna-sync-alert-
luna-upgrade-vm-out.
luna-vitals-
new-worktree-
pipeline-cadence.
poller-
pp-altcfg-
pp-cli-bare-cwd-
pp-cli-bare-home-
pp-cli-cwd-
pp-cli-home-
pp-cwd-
pp-cwd2-
pp-home-
pp-home2-
pp-home3-
pp-home4-
pp-reg-
pp-root-
pull-cadence-
qmd-cadence-test.
qmd-cadence.
qmd-ship.
qmd-staleness.
qmd-staleness-notice.
qmd-staleness-test.
quiet-run-
spawn-bad-
spawn-claudex-test-trust-
spawn-glm-test-trust-
spawn-proj-
telegram-ast-
telegram-bus-
telegram-notification-payload.
telegram-session-end-payload.
tg-dl-
tv-test-
waw-
'

if [ "$BARE_MKTEMP" -eq 1 ]; then
    PREFIXES="$PREFIXES
tmp."
fi
if [ -n "$HIMMEL_ROOT" ] && [ "$ROOT" = "${HIMMEL_ROOT%/}" ]; then
    PREFIXES="$PREFIXES
run."
fi

MINS=$(( HOURS * 60 ))

find_args=""
set --
for p in $PREFIXES; do
    if [ -z "$find_args" ]; then
        set -- -name "$p*"
        find_args=x
    else
        set -- "$@" -o -name "$p*"
    fi
done

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || { echo "tmp-sweep: cannot load scripts/lib/prim.sh" >&2; exit 2; }
WORK=$(tmpdir) || { echo "tmp-sweep: mktemp -d failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
LIST="$WORK/matches"

count_lines() { wc -l < "$1" | tr -d '[:space:]'; }

find "$ROOT" -maxdepth 1 -mindepth 1 -print > "$WORK/all" 2>/dev/null
before=$(count_lines "$WORK/all")
find "$ROOT" -maxdepth 1 -mindepth 1 ! -type l -mmin +"$MINS" \
    \( "$@" \) -print > "$LIST" 2>/dev/null
matched=$(count_lines "$LIST")

echo "tmp-sweep: root=$ROOT older-than=${HOURS}h mode=$([ "$APPLY" -eq 1 ] && echo apply || echo dry-run)"
echo "tmp-sweep: top-level entries before: $before"
echo "tmp-sweep: matched (ours, older than ${HOURS}h): $matched"

if [ "$matched" -gt 0 ]; then
    echo "tmp-sweep: per-prefix counts"
    printf '%s\n' "$PREFIXES" | sed '/^[[:space:]]*$/d' > "$WORK/prefixes"
    awk '
      NR == FNR { pfx[++n] = $0; next }
      {
        name = $0
        sub(".*/", "", name)
        for (i = 1; i <= n; i++)
          if (substr(name, 1, length(pfx[i])) == pfx[i]) { c[pfx[i]]++; next }
        c["(other)"]++
      }
      END { for (k in c) printf "  %8d  %s\n", c[k], k }
    ' "$WORK/prefixes" "$LIST" | sort -rn

    if [ "$BYTES" -eq 1 ]; then
        kb=$(tr '\n' '\0' < "$LIST" | xargs -0 du -sk 2>/dev/null | awk '{s+=$1} END {print s+0}')
        echo "tmp-sweep: reclaimable: ${kb} KB"
    else
        echo "tmp-sweep: reclaimable bytes not computed (--bytes; slow, walks every matched tree)"
    fi
fi

if [ "$APPLY" -ne 1 ]; then
    echo "tmp-sweep: dry-run — nothing deleted (re-run with --apply)"
    exit 0
fi

if [ "$matched" -gt 0 ]; then
    find "$ROOT" -maxdepth 1 -mindepth 1 ! -type l -mmin +"$MINS" \
        \( "$@" \) -exec rm -rf {} + 2>/dev/null
fi
find "$ROOT" -maxdepth 1 -mindepth 1 -print > "$WORK/all" 2>/dev/null
after=$(count_lines "$WORK/all")
echo "tmp-sweep: top-level entries after: $after (removed $(( before - after )))"

if [ "$matched" -gt 0 ]; then
    find "$ROOT" -maxdepth 1 -mindepth 1 ! -type l -mmin +"$MINS" \
        \( "$@" \) -print > "$WORK/left" 2>/dev/null
    grep -Fxf "$LIST" "$WORK/left" > "$WORK/survivors" 2>/dev/null
    leftover=$(count_lines "$WORK/survivors")
    if [ "$leftover" -gt 0 ]; then
        echo "tmp-sweep: shortfall — $leftover of $matched matched entries survived --apply (in use, or not ours to delete)" >&2
        exit 3
    fi
fi
exit 0
