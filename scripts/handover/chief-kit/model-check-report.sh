#!/usr/bin/env bash
# Worker-run evidence for a PR that changes a modelled source; never a GO or a substitute for review.
# Prepared models and the pinned upstream /statechart compiler stay outside this repo.
# Exit: 0 bounded checks hold; 1 counterexample or confirmed replay; 2 error, or incomplete checks or replay; 3 off: Java absent, or a model id where no test may start on this computer or its tests go elsewhere.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
usage() {
    echo 'usage: model-check-report.sh <pr> <queue-lock|succession-tracker|model-id> <spec.tla> <view.mjs>' >&2
    exit 2
}
error() { printf 'model-check-report: %s\n' "$*" >&2; exit 2; }
cd "$REPO" || error 'cannot enter repository'
existing_file() {
    local p="$1" t d
    [ -e "$p" ] || return 1
    while [ -L "$p" ]; do
        t="$(readlink "$p")" || return 1
        case "$t" in /*) p="$t" ;; *) case "$p" in */*) p="${p%/*}/$t" ;; *) p="$t" ;; esac ;; esac
    done
    case "$p" in */*) d="${p%/*}"; [ -n "$d" ] || d=/ ;; *) d=. ;; esac
    d="$(canon_path "$d")" || return 1
    printf '%s/%s\n' "${d%/}" "${p##*/}"
}
# shellcheck source=../../lib/prim.sh
[ -r "$HERE/../../lib/prim.sh" ] || error 'missing primitives'
. "$HERE/../../lib/prim.sh" || error 'cannot load primitives'
# shellcheck source=../../lib/sha256-bin.sh
. "$HERE/../../lib/sha256-bin.sh" || error 'cannot load sha256-bin'
# shellcheck source=../../lib/git-clean.sh
[ -r "$HERE/../../lib/git-clean.sh" ] || error 'missing git environment scrubber'
. "$HERE/../../lib/git-clean.sh" || error 'cannot load git environment scrubber'
git_env_scrub
[ "$#" -eq 4 ] || usage
pr="$1"; target="$2"; spec="$3"; view="$4"
case "$pr" in ''|0|*[!0-9]*) usage ;; esac
registry_path=scripts/qa/model-registry.json
model_id=''
case "$target" in
    queue-lock) source_path=scripts/handover/queue-lock.sh ;;
    succession-tracker) source_path=scripts/handover/chief-kit/succession-tracker.sh ;;
    *) model_id="$target"; source_path='' ;;
esac
head=''
read_pr() {
    local fields=headRefOid,files
    [ -z "$model_id" ] || fields=headRefOid,baseRefOid
    GH_READ_BIN="$HERE/../../lib/gh-read.sh"
    [ -f "$GH_READ_BIN" ] || GH_READ_BIN=gh
    if [ "$GH_READ_BIN" != gh ]; then
        # shellcheck source=/dev/null
        . "$GH_READ_BIN"
        gh_read_init
    fi
    metadata="$(timeout -k 5s 30s "$GH_READ_BIN" pr view "$pr" --json "$fields")" || error 'cannot read the PR'
    head="$(printf '%s' "$metadata" | jq -er '.headRefOid | select(test("^[0-9a-f]{40}$"))')" || error 'invalid PR head'
}
touches_source() {
    grep -qxF -- "$source_path" <<< "$changed" || error "PR does not touch $(printf '%s' "$source_path" | tr '\n' ' ')"
}
if [ -n "$model_id" ]; then
    open_way='the suites of the change run with pr-check-prepublish.sh check --tests github'
    here="$(bash "$HERE/../../cr/pr-check-offbox.sh" tests-here)" || error "not run; cannot tell whether a test may start on this computer: repair the settings named above, or $open_way"
    [ -z "$here" ] || { echo "model-check-report: not run; a model id runs the suites of the change, and no test may start on this computer (PREPUBLISH_TESTS_HERE is $here): $open_way" >&2; exit 3; }
    place="$(bash "$HERE/../../cr/pr-check-offbox.sh" place)" || error 'cannot read where the tests of this computer run'
    case "$place" in
        ''|boat) ;;
        *) echo "model-check-report: not run; a model id runs the suites of the change, and the tests of this computer go to a test machine (PREPUBLISH_OFFBOX is $place). Item 19 of the ready check asks for those suites before the merge." >&2; exit 3 ;;
    esac
    for cmd in timeout jq gh; do command -v "$cmd" >/dev/null || error "missing $cmd"; done
    read_pr
    registry="$(git show "$head:$registry_path")" || error "cannot read $registry_path at PR head $head; chief must make the head object available first"
    ids="$(printf '%s' "$registry" | jq -er '[.models[].id] | join(" ")')" || error 'unreadable model registry at PR head'
    source_path="$(printf '%s' "$registry" | jq -r --arg id "$model_id" '.models[] | select(.id == $id) | .synced.blobs[].path')" || error 'unreadable model registry at PR head'
    [ -n "$source_path" ] || error "unknown target $model_id; use queue-lock, succession-tracker or a registered model id: $ids"
    while IFS= read -r p; do
        case "/$p/" in //*|*/../*|*/./*) error "unsafe source path in the model registry: $p" ;; esac
    done <<< "$source_path"
    base="$(printf '%s' "$metadata" | jq -er '.baseRefOid | select(test("^[0-9a-f]{40}$"))')" || error 'invalid PR base'
    merge_base="$(git merge-base "$base" "$head")" || error "cannot compare PR base $base with head $head; chief must make both commits available first"
    changed="$(git -c core.quotePath=false diff --name-only --no-renames "$merge_base" "$head")" || error 'cannot list the files the PR changes'
    touches_source
fi
java="$(command -v "${JAVA:-java}")" || java=""
if [ -z "$java" ] || [ ! -x "$java" ]; then
    echo 'model-check-report: not run; optional Java is absent. Install OpenJDK 21 (Ubuntu: sudo apt install openjdk-21-jre-headless; Arch: sudo pacman -S jre21-openjdk), then retry. No automatic install.' >&2
    exit 3
fi
jar="${TLA2TOOLS:-}"
[ -f "$jar" ] || error 'set TLA2TOOLS to an external tla2tools.jar v1.7.4 (sha256-checked)'
work="$(tmpdir)" || error 'cannot create private tool directory'
trap 'rm -rf "$work"' EXIT
cp "$jar" "$work/tla2tools.jar" || error 'cannot snapshot TLC jar'
sha=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
actual="$(sha256_hex "$work/tla2tools.jar")" || error 'cannot hash TLC jar'
[ "${actual%% *}" = "$sha" ] || error 'tla2tools.jar sha256 mismatch; expected v1.7.4, nothing executed'
runner="$(existing_file "${STATECHART:-}")" || error 'set STATECHART to the pinned statechart executable (cursor/plugins bf0c7cd8)'
[ -x "$runner" ] || error 'STATECHART is not executable'
case "$runner" in
    */marketplace/plugins/pstack/skills/statechart/scripts/statechart)
        approved_tree=101703b74b084c2bbc497ca54900cf91da85507abff3d16c50c36cd31e5cb3c2 ;;
    *) approved_tree=bdaaae64c31c8a71f50d76f2168379d728ea6744007b70453e6f8865791b13d6 ;;
esac
cp -R "$(dirname "$runner")" "$work/statechart" || error 'cannot snapshot statechart tree'
runner="$work/statechart/$(basename "$runner")"
runner_sha="$(python3 -I - "$work/statechart" <<'TREE'
import hashlib, pathlib, sys
root = pathlib.Path(sys.argv[1])
h = hashlib.sha256()
for p in sorted(root.rglob('*')):
    if p.is_symlink():
        raise SystemExit(f'symlink in compiler tree: {p}')
    if p.is_dir():
        continue
    if not p.is_file():
        raise SystemExit(f'non-file in compiler tree: {p}')
    h.update(p.relative_to(root).as_posix().encode() + b'\0')
    h.update(hashlib.sha256(p.read_bytes()).digest())
print(h.hexdigest())
TREE
)" || error 'cannot hash statechart tree'
[ "$runner_sha" = "$approved_tree" ] || error 'statechart tree sha256 mismatch; nothing executed'
jar="$(existing_file "$jar")" || error 'missing TLC jar'
case "$jar" in "$REPO"/*) error 'TLC must stay outside the repo' ;; esac
spec="$(existing_file "$spec")" || error 'missing model'
view="$(existing_file "$view")" || error 'missing view'
case "$spec" in *.tla) ;; *) error 'model must end in .tla' ;; esac
cfg="${spec%.tla}.cfg"
[ -f "$cfg" ] || error 'model needs an adjacent .cfg with fixed small constants (at most 4 busy-loop steps)'
for input in "$spec" "$view"; do
    case "$input" in "$REPO"/*) error 'write the model and view in external scratch, not the repo' ;; esac
done
for cmd in timeout python3 jq gh; do command -v "$cmd" >/dev/null || error "missing $cmd"; done
# shellcheck source=../../lib/load-dotenv.sh
[ -r "$HERE/../../lib/load-dotenv.sh" ] || error 'missing dotenv resolver'
. "$HERE/../../lib/load-dotenv.sh" || error 'cannot load dotenv resolver'
# shellcheck source=../../lib/handover-path.sh
[ -r "$HERE/../../lib/handover-path.sh" ] || error 'missing handover resolver'
. "$HERE/../../lib/handover-path.sh" || error 'cannot load handover resolver'
# shellcheck source=../../lib/user-slug.sh
[ -r "$HERE/../../lib/user-slug.sh" ] || error 'missing user resolver'
. "$HERE/../../lib/user-slug.sh" || error 'cannot load user resolver'
load_dotenv --root "$(_load_dotenv_primary_for "$REPO")" HANDOVER_DIR USER_SLUG || error 'cannot resolve state environment'
root="$(handover_root)" || error 'cannot resolve handover root'
slug="$(user_slug)" || error 'cannot resolve user slug'
case "$slug" in ''|.|..|*[!A-Za-z0-9_.-]*) error 'unsafe user slug' ;; esac
if [ -z "$head" ]; then
    read_pr
    changed="$(printf '%s' "$metadata" | jq -r '.files[].path')" || error 'cannot read the PR files'
    touches_source
    git show "$head:$source_path" > "$work/source.sh" || error 'PR head object unavailable; chief must make it available first'
fi
bucket="$root/$slug/himmel/model-check"
p="$bucket"
while [ "$p" != / ]; do [ ! -L "$p" ] || error "symlink output component: $p"; p="$(dirname "$p")"; done
mkdir -p "$bucket" || error 'cannot create report bucket'
# prim-ok: durable evidence needs a PR/head-prefixed name in its bucket, not a generic scratch tmpdir.
run="$(mktemp -d "$bucket/pr-$pr-$head-$target.XXXXXX")" || error 'cannot create report directory'
mkdir "$run/inputs" || error 'cannot create input directory'
cp "$spec" "$run/inputs/$(basename "$spec")" || error 'cannot snapshot model'
cp "$cfg" "$run/inputs/$(basename "$cfg")" || error 'cannot snapshot config'
cp "$view" "$run/inputs/view.mjs" || error 'cannot snapshot view'
if [ -z "$model_id" ]; then
    cp "$work/source.sh" "$run/inputs/source.sh" || error 'cannot snapshot source'
    source_label="$source_path"
else
    while IFS= read -r p; do
        git cat-file -e "$head:$p" 2>/dev/null || continue
        mkdir -p "$run/inputs/sources/$(dirname "$p")" || error 'cannot create source directory'
        git show "$head:$p" > "$run/inputs/sources/$p" || error "cannot snapshot $p"
    done <<< "$source_path"
    source_label="$model_id: $(printf '%s' "$source_path" | tr '\n' ' ')"
fi
java="$(existing_file "$java")" || error 'cannot resolve Java executable'
replay_verdict=''
replay_note() {
    local ids
    git cat-file -e "$head:$registry_path" 2>/dev/null || return 0
    ids="$(git show "$head:$registry_path" | jq -r --arg t "$target" '[.models[] | select(.report_target == $t) | .id | gsub("[^A-Za-z0-9._-]"; "?")] | join(", ")')" || return 0
    [ -n "$ids" ] || return 0
    printf '## Real-code replay\n\nNot run for the target %s. This is not a pass. Run the report with a model id: %s.\n\n' "$target" "$ids" > "$work/replay.md"
}
replay_model() {
    local result='' reason='' bundle=none meaning
    replay_verdict=NOT-RUN
    if ! command -v node >/dev/null; then reason='node is not installed'
    else
        printf '%s\n' "$registry" > "$work/model-registry.json"
        result="$(JAVA="$java" TLA2TOOLS="$work/tla2tools.jar" timeout -k 10s 1800s node "$HERE/../../qa/qa-model-replay.mjs" \
            --repo "$REPO" --base "$base" --head "$head" --model "$model_id" --registry "$work/model-registry.json" \
            --bucket "$root/$slug/himmel" --out "$work/replay" --json 2> "$run/replay.log")" || true
        if reason="$(printf '%s' "$result" | jq -er '.models[0].reason | gsub("\\s+"; " ")' 2>> "$run/replay.log")"; then
            replay_verdict="$(printf '%s' "$result" | jq -r '.models[0].verdict')"
            cp -R "$work/replay/$model_id" "$run/replay" || error 'cannot retain the replay bundle'
            bundle="$run/replay/bundle.json"
        else
            reason="the replay gave no result; see $run/replay.log"
        fi
    fi
    case "$replay_verdict" in
        CONFIRMED) meaning='A confirmed product failure on the real code.' ;;
        CLEAR-BOUNDED) meaning='Clear only within the model bounds and the suites that ran.' ;;
        PREEXISTING) meaning='The base breaks the same way, so this PR did not cause it. This is not a pass.' ;;
        *) meaning='This is not a product failure. This is not a pass.' ;;
    esac
    {
        printf '## Real-code replay\n\nModel: %s\nVerdict: %s\nReason: %s\nBundle: %s\nHead: %s\n%s\n' \
            "$model_id" "$replay_verdict" "$reason" "$bundle" "$head" "$meaning"
        grep -qxF -- "$registry_path" <<< "$changed" &&
            printf 'This PR changes %s; the replay used the head copy, so check that change.\n' "$registry_path"
        printf '\n'
    } > "$work/replay.md"
}
add_replay() {
    [ -s "$work/replay.md" ] || return 0
    python3 -I - "$run/report.md" "$work/replay.md" "$replay_verdict" <<'REPLAY'
import pathlib, sys
report, section = map(pathlib.Path, sys.argv[1:3])
text, added = report.read_text(), section.read_text()
mark = '## Model configuration'
text = text.replace(mark, added + mark, 1) if mark in text else text + '\n' + added
if sys.argv[3] == 'CONFIRMED':
    text = 'The real-code replay confirms a product failure.\n\n' + text
report.write_text(text)
REPLAY
}
recheck_head() {
    local latest
    latest="$(timeout -k 5s 30s "$GH_READ_BIN" pr view "$pr" --json headRefOid --jq .headRefOid)" || error "cannot recheck PR head; report is not current: $run/report.md"
    [ "$latest" = "$head" ] || error "PR head changed; discard this stale report: $run/report.md"
}
limit="$(command -v timeout)" || error 'missing timeout'
{
    printf '#!/usr/bin/env bash\nexec %q -k 5s 60s %q -Xmx512m -XX:ActiveProcessorCount=2 "$@"\n' "$limit" "$java"
} > "$work/java" || error 'cannot write bounded Java wrapper'
chmod +x "$work/java" || error 'cannot prepare bounded Java wrapper'
rc=0
JAVA="$work/java" TLA2TOOLS="$work/tla2tools.jar" timeout -k 10s 300s "$runner" \
    "$run/inputs/$(basename "$spec")" --config "$run/inputs/$(basename "$cfg")" \
    --view "$run/inputs/view.mjs" --out "$run/output" > "$run/runner.log" 2>&1 || rc=$?
if [ -n "$model_id" ]; then replay_model; else replay_note; fi
if [ "$rc" -gt 1 ] || [ ! -s "$run/output/report.md" ]; then
    printf 'Model checking did not complete; no bug or shortest path can be ruled out.\n\nPR: #%s\nHead: %s\nTarget: %s\nStatechart tree SHA-256: %s\nRunner exit: %s\nSee runner.log.\n' "$pr" "$head" "$source_label" "$runner_sha" "$rc" > "$run/report.md"
    add_replay || error "cannot add the replay to $run/report.md"
    printf 'model-check-report: incomplete: %s\n' "$run/report.md" >&2
    [ "$replay_verdict" = CONFIRMED ] || exit 2
    recheck_head
    exit 1
fi
if ! python3 -I - "$run" "$pr" "$head" "$source_label" "$runner_sha" <<'PY'
import pathlib, re, sys
run, pr, head, target, runner_sha = sys.argv[1:]
p = pathlib.Path(run)
text = (p / 'output/report.md').read_text()
bugs = list(re.finditer(r'^## ([^\n]+) breaks\n(.*?)(?=^## |\Z)', text, re.M | re.S))
if bugs:
    bug = bugs[0]
    steps = re.findall(r'^\d+\. (.+)$', bug[2], re.M)
    if steps and 'The shortest path has ' in bug[2]:
        sentence = f'{bug[1]} breaks; the shortest path is ' + ' → '.join(steps) + '.'
    else:
        sentence = f'{bug[1]} breaks; the shortest path is unavailable, so read the TLC counterexample before ruling.'
elif '## Rules not checked' in text or '## TLC stopped' in text:
    sentence = 'Model checking is incomplete; no bug or shortest path can be ruled out.'
elif re.search(r'^## Rules that hold$', text, re.M):
    sentence = 'No bug was found in this bounded model; there is no counterexample path.'
else:
    sentence = 'Model checking is incomplete; no bug or shortest path can be ruled out.'
header = (f'{sentence}\n\nPR: #{pr}\nHead: {head}\nTarget: `{target}`\n'
          f'Statechart tree SHA-256: {runner_sha}\n'
          'Evidence only: a clean report never replaces the judge.\n'
          'Limits: 512 MiB heap, 60 seconds per JVM, 300 seconds total; '
          'model constants and fidelity require judge review.\n\n')
config = next((p / 'inputs').glob('*.cfg')).read_text()
(p / 'report.md').write_text(header + '## Model configuration\n\n```\n' + config + '```\n\n' + text)
PY
then
    error "cannot format report; inspect $run/runner.log"
fi
add_replay || error "cannot add the replay to $run/report.md"
chart=none
if [ -s "$run/output/chart.mmd" ]; then
    cp "$run/output/chart.mmd" "$run/chart.mmd" || error 'cannot retain chart'
    chart="$run/chart.mmd"
fi
recheck_head
if [ "$replay_verdict" = CONFIRMED ]; then rc=1
elif grep -Eq '^Model checking is incomplete;|^## (Rules not checked|TLC stopped)' "$run/report.md"; then rc=2
elif [ "$rc" -eq 0 ]; then case "$replay_verdict" in ''|CLEAR-BOUNDED) ;; *) rc=2 ;; esac; fi
printf 'model-check-report: report=%s chart=%s head=%s exit=%s\n' "$run/report.md" "$chart" "$head" "$rc"
[ -z "$replay_verdict" ] || printf 'model-check-report: replay=%s\n' "$replay_verdict"
exit "$rc"
