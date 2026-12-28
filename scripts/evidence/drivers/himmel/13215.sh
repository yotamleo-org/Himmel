#!/usr/bin/env bash
# evidence: six models of the registry are matched to the code they stand for, so the audit no longer calls them stale; the audit and the health check still report a model whose code moved, and the replay step of the prepublish check still fails a broken modelled script, passes a harmless edit and starts no Java for a change that no model covers
# verify: feature
# mutate: scripts/qa/model-registry.json::"path": "scripts/state/observe.sh",
# not-shown: that the six models hold (a real TLC run, https://github.com/tlaplus/tlaplus; a stand-in java answers here), the other models, the rest of the prepublish check and of the health check, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
command -v node >/dev/null 2>&1 || setup "no node"
command -v jq >/dev/null 2>&1 || setup "no jq"
work="$(mktemp -d "${TMPDIR:?}/ev-13215.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
for f in ns_note ns_traps replay_run model_replay replay_report; do sed -n "/^$f() {\$/,/^}\$/p" "$ROOT/scripts/cr/pr-check-prepublish.sh"; done > "$work/step.sh"
sed -n '/^note() /p' "$ROOT/scripts/cr/pr-check-prepublish.sh" >> "$work/step.sh"
grep -q '^model_replay() {$' "$work/step.sh" || no "the prepublish check has no model replay step"

cat > "$work/world.mjs" <<'JS'
import { chmodSync, cpSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const [root, dir] = process.argv.slice(2);
const { put, repoWith, station } = await import(join(root, 'scripts/qa/qa-fixtures.mjs'));
const { blobOf } = await import(join(root, 'scripts/qa/qa-lib.mjs'));
const repo = join(dir, 'repo');
const good = { 'thing.sh': 'echo held\n', 'test-thing.sh': 'test "$(bash thing.sh)" = held || { echo "FAIL the lock is lost"; exit 1; }\n', 'readme': 'a\n' };
const shas = repoWith(repo, [good, { readme: 'b\n' }, { 'thing.sh': 'echo held # same\n' }, { 'thing.sh': 'echo lost\n' }]);
const s = station(dir, { blob: blobOf(repo, shas[2], 'thing.sh') });
for (const d of ['scripts/qa', 'scripts/lib', 'scripts/state']) cpSync(join(root, d), join(dir, 'anchor', d), { recursive: true });
rmSync(join(dir, 'anchor/scripts/qa/model-registry.json'));
cpSync(s.registry, join(dir, 'anchor/scripts/qa/model-registry.json'));
// one model file the audit finds, so that the health check sees a state folder that keeps models
put(dir, 'bucket/specs/Old.tla', '---- MODULE Old ----\n====\n');
const listed = JSON.parse(readFileSync(join(dir, 'anchor/scripts/qa/model-registry.json'), 'utf8'));
listed.not_registered.push({ spec: 'specs/Old.tla', reason: 'an old copy' });
writeFileSync(join(dir, 'anchor/scripts/qa/model-registry.json'), JSON.stringify(listed));
put(dir, 'bin/java-seen', `#!/bin/sh\necho java >> '${dir}/java.log'\nexec '${dir}/bin/java' "$@"\n`);
chmodSync(join(dir, 'bin/java-seen'), 0o755);
put(dir, 'shas', `${shas.join('\n')}\n`);
JS
node "$work/world.mjs" "$ROOT" "$work" || setup "the demo repository was not built"
{ read -r base; read -r docs; read -r same; read -r broken; } < "$work/shas"
mkdir -p "$work/state/user/himmel" || setup "no state folder"
cp -R "$work/bucket/." "$work/state/user/himmel/" || setup "no state folder"
export HANDOVER_DIR="$work/state" USER_SLUG=user JAVA="$work/bin/java-seen" TLA2TOOLS="$work/tla2tools.jar" HIMMEL_SUITE_SEMAPHORE_DIR="$work/slots"

step() (
    cd "$work/repo" || exit 2
    # shellcheck disable=SC2034 # the step under test reads these
    anchor=$work/anchor/scripts common=$work/repo/.git mb=$1 tip=$2 tmp=$work/tmp.$3 ns_pids=()
    mkdir "$tmp"
    # shellcheck disable=SC2329 # the step under test calls these
    {
    fail() { printf 'FAIL %s: %s -> %s\n' "$1" "$2" "$3"; }
    pass() { printf 'PASS %s\n' "$1"; }
    skip() { printf 'SKIP %s %s\n' "$1" "$2"; }
    }
    # shellcheck disable=SC1091
    . "$ROOT/scripts/lib/portable-timeout.sh"
    # shellcheck disable=SC1091
    . "$ROOT/scripts/lib/prim.sh"
    # shellcheck disable=SC1091
    . "$work/step.sh"
    model_replay
) 2>> "$work/step.err"
show() { printf '%s: %s\n' "$1" "${out%% *}"; }
: > "$work/java.log"
out=$(step "$base" "$docs" 1); show "a change no model covers"
[ "$out" = 'SKIP model-replay no-registered-model' ] || no "an uncovered change was not skipped"
[ ! -s "$work/java.log" ] || no "an uncovered change started Java"
out=$(step "$docs" "$same" 2); show "a harmless edit"
[ "$out" = 'PASS model-replay' ] || no "a harmless edit did not pass"
[ -s "$work/java.log" ] || no "the harmless edit started no Java, so the check above proves nothing"
out=$(step "$same" "$broken" 3); show "a broken script"
case "$out" in 'FAIL model-replay: thing: bash test-thing.sh breaks twice on head and the base run is pass'*) ;; *) no "a broken script did not fail the step" ;; esac
[ -f "$(jq -r '.models[0].bundle' "$work/repo/.git/qa-replay/$broken.json")" ] || no "the evidence was not kept"
export TLA2TOOLS="$work/none.jar"
rm -rf "$work/repo/.git/qa-replay"
out=$(step "$docs" "$same" 4); out=${out%%; run *}; show "no model checker, harmless edit"
case "$out" in 'NOTE model-replay: not a pass, not a product failure: INCONCLUSIVE thing: '*) ;; *) no "a missing model checker was not reported as open" ;; esac
out=$(step "$same" "$broken" 5); show "no model checker, broken script"
case "$out" in 'FAIL model-replay: thing: '*) ;; *) no "a broken script passed because the model checker is missing" ;; esac
mkdir "$work/repo/scripts" || setup "no folder for the scripts"
cp -R "$work/anchor/scripts/." "$work/repo/scripts/" || setup "no copy of the scripts"
seen=$(node "$work/repo/scripts/qa/qa-model-replay.mjs" audit 2>> "$work/step.err")
printf '%s\n' "$seen" | grep -qx 'stale thing: thing.sh' || no "the audit does not name the model whose code moved"
echo "a model whose code moved: the audit names it"
said=$(
    # shellcheck disable=SC2034 # the row under test reads it
    REPO_ROOT=$work/repo
    # shellcheck disable=SC2329 # the row under test calls this
    emit() { printf '%s|%s' "$1" "$3"; }
    lib=$work/repo/scripts/lib
    # shellcheck disable=SC1091
    . "$lib/doctor-statechart-checks.sh" && statechart_check_models
) 2>> "$work/step.err"
case "$said" in 'INFO|TLA+ models: 1 stale '*) ;; *) no "the health check does not count the model" ;; esac
echo "the health check counts it: INFO"

six='state-db-ingest api-credit-ledger queue-lock-release ci-lease succession-relay merge-and-go-gates'
mkdir -p "$work/tree" "$work/empty" || setup "no folder for the sources"
# shellcheck disable=SC2086 # the ids are one word each
jq -r '.models[] | select(.id as $id | $ARGS.positional | index($id)) | .synced.blobs[].path | strings' \
    "$ROOT/scripts/qa/model-registry.json" --args $six > "$work/sources" || setup "the registry cannot be read"
while read -r path; do
    [ -f "$ROOT/$path" ] || continue
    mkdir -p "$work/tree/$(dirname "$path")" || setup "no folder for a source"
    cp "$ROOT/$path" "$work/tree/$path" || setup "a source was not copied"
done < "$work/sources"
git -C "$work/tree" init -q || setup "no repository for the sources"
git -C "$work/tree" add -A -f || setup "the sources were not added"
git -C "$work/tree" -c user.name=ev -c user.email=ev@example.invalid -c core.hooksPath=/dev/null commit -qm sources \
    || setup "the sources were not committed"
seen=$(node "$ROOT/scripts/qa/qa-model-replay.mjs" audit --repo "$work/tree" --bucket "$work/empty" 2>> "$work/step.err")
grep -q '^qa-model-replay: ' <<< "$seen" || setup "the audit of the real registry did not run"
for id in $six; do
    jq -e --arg id "$id" 'any(.models[]; .id == $id)' "$ROOT/scripts/qa/model-registry.json" >/dev/null || no "$id has no row"
    ! grep -q "^stale $id: " <<< "$seen" || no "$id is not matched to its code"
    echo "$id: matched to its code"
done
echo "EVIDENCE-CLAIM holds"
