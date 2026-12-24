#!/usr/bin/env bash
# evidence: a purge uninstall stops the qmd MCP server started from the ledger's fork path, keeps that fork path and names it (--yes is no yes to removing it), and leaves a qmd server from any other path running.
# not-shown: a real install, a real bun or qmd binary (a stand-in process with the same command line answers), the plugin, hook and task legs
# not-shown: the macOS launchd or systemd boot unit, which this uninstall leg does not touch
set -u

tree=$PWD
base="$(cd -P -- "${TMPDIR:?}" && pwd)"
w="$(mktemp -d "$base/ev-12603.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
pids=()
# shellcheck disable=SC2329 # the EXIT trap invokes cleanup
cleanup() { [ "${#pids[@]}" -eq 0 ] || kill "${pids[@]}" 2>/dev/null; rm -rf "$w"; }
trap cleanup EXIT
unset QMD_FORK_DIR HIMMEL_PROVENANCE_DIR CLAUDE_CONFIG_DIR HIMMEL_USER_SETTINGS HIMMELCTL_CACHE_DIR TELEGRAM_CHANNEL_DIR BRIDGE_ROOT PIPELINE_BAT_DIR QMD_CADENCE_BAT_DIR GRAPHMAP_BAT_DIR GRAPH_CHOICES_BAT_DIR HIMMEL_OBSERVABILITY_CONFIG

[ -f "$tree/scripts/lib/qmd-bin.sh" ] || { echo "EVIDENCE-CLAIM fails: run this driver from the repository root"; exit 1; }
# shellcheck disable=SC1091
. "$tree/scripts/lib/provenance.sh"
# shellcheck disable=SC1091
. "$tree/scripts/lib/qmd-bin.sh"

bad=""
export HOME="$w/home"
mkdir -p "$HOME/.claude" "$w/elsewhere"
printf '{}\n' >"$HOME/.claude/settings.json"
fork="$(_qmd_fork_dir)"
case "$fork" in "$HOME"/*/qmd-fork) ;; *) echo "EVIDENCE-CLAIM fails: the fork path is not the install default"; exit 1 ;; esac
mkdir -p "$fork"
git -C "$fork" init -q
printf 'fork file\n' >"$fork/tracked.txt"
git -C "$fork" add -A
git -C "$fork" -c user.email=evidence-driver -c user.name=ev commit -qm seed
git init -q --bare "$w/origin.git"
git -C "$fork" remote add origin "$w/origin.git"
git -C "$fork" push -q origin HEAD:refs/heads/main
stamp="$(QMD_FORK_DIR="$fork" _qmd_build_stamp)"
printf 'ok\n' >"$stamp"
(
    prov_begin --writer install.sh -- ev-12603 >/dev/null
    prov_record create file "$stamp" --pre-absent --post-file "$stamp" \
        --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
    prov_end ok >/dev/null
)

standin() { perl -e 'exec {$^X} "bun", "-e", "sleep 1000", @ARGV' "$@" >/dev/null 2>&1 & echo $!; }
alive() { kill -0 "$1" 2>/dev/null && echo alive || echo gone; }

srv="$(standin "$fork/dist/cli/qmd.js" mcp --http --port 18181)"
other="$(standin "$w/elsewhere/qmd.js" mcp --http --port 18181)"
pids=("$srv" "$other")
sleep 1

echo "1. before: a server from the fork path and one from another path are running"
echo "   fork-path server: $(alive "$srv"), other-path server: $(alive "$other")"
{ [ "$(alive "$srv")" = alive ] && [ "$(alive "$other")" = alive ]; } || { echo "EVIDENCE-CLAIM fails: the stand-in servers did not start"; exit 1; }

echo "2. uninstall --yes --purge-state"
out="$(cd "$w" && bash "$tree/scripts/uninstall.sh" --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
rc=$?
printf '%s\n' "$out" | grep 'qmd fork checkout\|qmd server\|not confirmed\|suspicious' | sed "s|$HOME|~|g; s|^|   |"
state=removed
[ ! -e "$fork" ] || state=present
echo "   exit $rc, checkout $state, fork-path server: $(alive "$srv"), other-path server: $(alive "$other")"
[ "$rc" -eq 0 ] || bad="$bad exit-$rc"
[ "$state" = present ] || bad="$bad checkout-removed"
printf '%s\n' "$out" | grep -q -F "kept: $fork (not confirmed)" || bad="$bad checkout-not-named"
[ "$(alive "$srv")" = gone ] || bad="$bad fork-server-still-running"
[ "$(alive "$other")" = alive ] || bad="$bad other-server-killed"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
