#!/usr/bin/env bash
# evidence: the bypass daemon's request check accepts claude-sonnet-5-6 and claude-opus-5-6, still accepts claude-sonnet-5-5, and refuses an unlisted model.
# verify: fix
# mutate: scripts/station-ops/bypass-launchd.sh::["haiku", "sonnet", "opus"].includes(e.family)
# not-shown: a live launch after a Telegram go code (https://core.telegram.org/bots/api), the t3-maintainer-launch kind, which calls the same model_ok, and a restart of the running daemon
set -u

bad=""
work=$(mktemp -d "${TMPDIR:-$HOME}/ev-13205.XXXXXX") || { echo "EVIDENCE-CLAIM fails: mktemp"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

r="$work/repo"
mkdir -p "$r/scripts/station-ops" "$r/scripts/himmelctl/lib" "$r/scripts/lanes" "$r/scripts/models" "$work/bucket/bypass-queue"
list=$(node scripts/lib/supported-models.cjs path) || { echo "EVIDENCE-CLAIM fails: no model list path"; exit 1; }
for f in station-ops/bypass-launchd.sh station-ops/bypass-flag-tiers.tsv himmelctl/lib/bypass-flags.json lanes/routing-table.json "${list#scripts/}"; do
    cp "scripts/$f" "$r/scripts/$f" || { echo "EVIDENCE-CLAIM fails: cannot copy $f"; exit 1; }
done
cp -R scripts/lib "$r/scripts/lib"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t@t "$@"; }
if ! { g -C "$r" init -q && g -C "$r" add -A && g -C "$r" commit -q -m seed; }; then
    echo "EVIDENCE-CLAIM fails: cannot seed the copy"; exit 1
fi

b=$(cd "$work/bucket" && pwd -P)
brief="$b/ACME-1-N1-sweep-pr1.md"
printf '# brief\n' > "$brief"
check() {
    local got
    printf '%s\n' "brief=$brief" "model=$1" chief=ACME-chief recommend=go > "$work/r.req"
    got=$(env -u CLAUDECODE bash "$r/scripts/station-ops/bypass-launchd.sh" --check --bucket "$b" --request "$work/r.req" 2>&1 | head -n 1)
    echo "   $1: $got"
    [ "$got" = "$2" ] || bad="$bad $1"
}
check claude-sonnet-5-6 accepted
check claude-opus-5-6 accepted
check claude-sonnet-5-5 accepted
check claude-sonnet-9-9 "refused: malformed: model"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
