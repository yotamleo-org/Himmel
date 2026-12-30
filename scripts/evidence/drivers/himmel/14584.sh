#!/usr/bin/env bash
# evidence: one real update of a test install that still has the code map's scheduled jobs takes their rows and runners away, leaves one search job, the user's row, the other job and the map folders as they were, and the doctor has no map row and no new red or yellow after it.
# verify: fix
# feature: install
# mutate: scripts/himmel-update.sh::"soft|-|retire_map_jobs|
# not-shown: a real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html), macOS, and an install made by the old programs; the old rows and runners are written here in their form
# not-shown: the update steps that need the network or a second program; they are left out with the updater's own --skip, and the pull reads a local origin
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
[ -f "$src/scripts/himmel-update.sh" ] || setup "no updater here"
command -v jq >/dev/null 2>&1 || setup "jq is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-14584.XXXXXX")" || setup "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
h="$w/h" repo="$w/repo" tab="$w/table"
jobs="$h/.claude/graphmap-cadence" choices="$h/.claude/graph-choices-cadence" search="$h/.claude/qmd-cadence"
mkdir -p "$w/bin" "$w/run" "$w/tmp" "$jobs" "$choices" "$search" "$repo/marketplace" "$h/vault/graphify-out" || setup "no scratch folders"

cat >"$w/bin/crontab" <<EOF
#!/bin/sh
case "\${1:-}" in -l) cat "$tab" ;; -) cat >"$tab.new" && mv "$tab.new" "$tab" ;; *) exit 2 ;; esac
EOF
chmod +x "$w/bin/crontab"
clean() {
    env -i HOME="$h" PATH="$w/bin:$PATH" TMPDIR="$w/tmp" XDG_RUNTIME_DIR="$w/run" LANG=C.UTF-8 USER=evidence LOGNAME=evidence \
        HIMMEL_OBSERVABILITY_CONFIG="$w/jobs.json" GIT_CONFIG_NOSYSTEM=1 HERMES_HOME="$w/none" CLAUDE_BIN="$w/none" CODEX_BIN="$w/none" HIMMEL_UPDATE_CLAUDE_BIN="$w/none" "$@"
}

{ cp -R "$src/scripts" "$repo/" && cp -R "$src/marketplace/.claude-plugin" "$repo/marketplace/" && cp "$src/.gitignore" "$repo/"; } || setup "no copy of the checkout"
{ git init -q --bare "$w/origin.git" && git init -q "$repo" && git -C "$repo" checkout -q -b main && git -C "$repo" add -A &&
    git -C "$repo" -c user.name=t -c user.email=t@t commit -q --no-verify -m install &&
    git -C "$repo" remote add origin "$w/origin.git" && git -C "$repo" push -q --no-verify -u origin main; } >/dev/null 2>&1 || setup "no installed checkout"
mkdir -p "$repo/graphify-out" || setup "no map folder"
echo '{"nodes":[1,2,3]}' | tee "$repo/graphify-out/graph.json" >"$h/vault/graphify-out/graph.json"

version="$(sed -n 's/^CADENCE_RUNNER_FORMAT_VERSION=//p' "$repo/scripts/lib/cadence-format.sh")"
runner() {
    printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n%s\nbash %s >>%s 2>&1\n' "$version" "$2" "$3" "${1%.sh}.log" >"$1" && chmod +x "$1"
    echo "[exit rc=0]" >"${1%.sh}.log"
}
g="$repo/scripts/graphify"
runner "$jobs/graphmap-luna.sh" "# weekly" "$g/refresh-graph-map.sh"
runner "$jobs/graphmap-himmel.sh" "# daily" "$g/refresh-graph-map.sh"
runner "$jobs/graphmap-ast-luna.sh" "# daily" "$g/ast-update.sh"
runner "$jobs/graphmap-ast-himmel.sh" "# hourly" "$g/ast-update.sh"
runner "$jobs/graphmap-publish-himmel.sh" "# publish" "$g/graph-cadence.sh"
runner "$jobs/graphmap-semantic-luna.sh" "# semantic" "$g/semantic-update.sh"
runner "$choices/graph-choices.sh" "# choices" "$g/graph-choices-pass.sh"
runner "$jobs/post-merge-refresh.sh" "# himmel-post-merge-mode: both" "$repo/scripts/luna/post-merge-refresh.sh --halves both"
runner "$search/qmd-reindex.sh" "# search" "$repo/scripts/luna/qmd-reindex.sh"
row() { echo "$1 $2 # HIMMEL-$3"; }
{
    echo '# my own table'
    echo '5 4 * * * /usr/bin/true --mine "two  blanks"'
    row '0 13 * * 0' "$jobs/graphmap-luna.sh" GraphMap-Luna
    row '20 13 * * *' "$jobs/graphmap-himmel.sh" GraphMap-Himmel
    row '0 5 * * *' "$search/qmd-reindex.sh" Qmd-Reindex
    row '30 6 * * *' "$jobs/graphmap-ast-luna.sh" GraphMapAst-Luna
    row '15 * * * *' "$jobs/graphmap-ast-himmel.sh" GraphMapAst-Himmel
    row '40 */3 * * *' "$jobs/graphmap-publish-himmel.sh" GraphPublish-Himmel
    row '50 */6 * * *' "$jobs/graphmap-semantic-luna.sh" GraphSemantic-Luna
    row '10 7 * * *' "$choices/graph-choices.sh" GraphChoices
    row '* * * * *' "$jobs/post-merge-refresh.sh" PostMergeRefresh
} >"$tab"
sed -n 's/.*# \(HIMMEL-.*\)$/\1/p' "$tab" | jq -Rn '{flows: [{name: "graphmap-luna", cadence_seconds: 604800}, {name: "qmd-reindex", cadence_seconds: 86400}], expected_tasks: [inputs]}' \
    >"$w/jobs.json" || setup "no list of expected jobs"

map_rows() { grep -cE '^[^#].*# HIMMEL-Graph' "$tab"; }
runners() { find "$jobs" "$choices" -name '*.sh' 2>/dev/null | wc -l | tr -d ' '; }
others() { grep -vE '# HIMMEL-(Graph|PostMergeRefresh)' "$tab"; }
maps() { (cd "$w" && find repo/graphify-out h/vault/graphify-out -type f -exec cksum {} + | sort); }
ids=""
for id in C8 C24 C33 C52 C92 C93 C94 C134 C138; do
    ! grep -qE "run_(check|heavy) $id " "$repo/scripts/himmel-doctor.sh" || ids="${ids:+$ids,}$id"
done
doctor() {
    clean bash "$repo/scripts/himmel-doctor.sh" --only "$ids" --json </dev/null 2>"$w/doctor.err" | jq -r 'select(.id) | "\(.sev) \(.id): \(.msg)"' >"$1"
    grep -q ' C24-' "$1" || { tail -n 5 "$w/doctor.err"; setup "the doctor did not answer"; }
}
of_map() { grep -i graph "$1"; }
shown() { grep -iE "graph| C24: | C24-" "$1" | brief; }
alarms() { grep -E '^(FAIL|WARN) ' "$1" | sort; }
brief() { sed -E 's/^([A-Z]+) (C[0-9]+)[^:]*: (.{0,90}).*/   \1 \2 \3/' | sed "s|$w|W|g"; }

others >"$w/others.before"
maps >"$w/maps.before"
echo "1. the install with the old jobs"
echo "   map rows: $(map_rows), runners: $(runners)"
[ "$(map_rows)/$(runners)" = 7/8 ] || setup "the old install is not complete"
doctor "$w/doctor.before"
echo "   doctor: $(grep -c . "$w/doctor.before") rows, of the map: $(of_map "$w/doctor.before" | grep -c .)"
shown "$w/doctor.before"

echo "2. the real update"
left_out="marketplace,jira_cli,config_ui,statechart,bypass_daemon,cgroup_watch,telegram,afk_helper,qmd_fork,hermes,luna_template,graphify,marketplaces,toolchain,clis,plugins" # t13b-ok: step names only, starts nothing
left_out="$left_out,plugin-refresh,tools,drift,env_migration,t3_providers,agy_profiles,harness_links,tmp_reap,codex,luna_mcp"
clean bash "$repo/scripts/himmel-update.sh" --skip "$left_out" -v </dev/null >"$w/update.out" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || { tail -n 15 "$w/update.out" | sed "s|$w|W|g"; setup "the update did not run through"; }
echo "   rows it says it removed: $(grep -c '^ *removed the crontab row: ' "$w/update.out")"

echo "3. the install after it"
doctor "$w/doctor.after"
bad=""
echo "   map rows: $(map_rows), runners: $(runners)"
[ "$(map_rows)" = 0 ] || bad="$bad map-rows-left"
[ "$(runners)" = 0 ] || bad="$bad runners-left"
n="$(grep -cE '^[^#].*# HIMMEL-PostMergeRefresh$' "$tab")"
tick="$(grep -E '^[^#].*# HIMMEL-PostMergeRefresh$' "$tab" | head -n 1)"
echo "   search jobs: $n"
[ "$n" = 1 ] || bad="$bad not-one-search-job"
case "$tick" in *" $search/post-merge-refresh.sh # "*) ;; *) bad="$bad search-job-still-the-old-one" ;; esac
grep -q -- '--halves search ' "$search/post-merge-refresh.sh" 2>/dev/null || bad="$bad search-runner-missing"
others >"$w/others.after"
if cmp -s "$w/others.before" "$w/others.after" && [ -x "$search/qmd-reindex.sh" ]; then echo "   the user's row and the other job: the same"; else echo "   the user's row or the other job: changed"; bad="$bad other-rows-changed"; fi
maps >"$w/maps.after"
if cmp -s "$w/maps.before" "$w/maps.after"; then echo "   the map folders: the same"; else echo "   the map folders: changed"; bad="$bad maps-changed"; fi
echo "   doctor: $(grep -c . "$w/doctor.after") rows, of the map: $(of_map "$w/doctor.after" | grep -c .)"
shown "$w/doctor.after"
[ -z "$(of_map "$w/doctor.after")" ] || bad="$bad doctor-names-the-map"
alarms "$w/doctor.before" >"$w/alarms.before"
alarms "$w/doctor.after" >"$w/alarms.after"
new="$(comm -13 "$w/alarms.before" "$w/alarms.after")"
echo "   new red or yellow: $(grep -c . <<<"$new")"
[ -z "$new" ] || { brief <<<"$new"; bad="$bad new-red-or-yellow"; }

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
