#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLAUDE_DRIVER="$ROOT/.claude/commands/pr-check.md"
CODEX_SKILL="$ROOT/.agents/skills/pr-check/SKILL.md"
PLUGIN_SKILL="$ROOT/marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md"
CONTEXT="$ROOT/scripts/cr/pr-check-context.sh"
PATHS_FILE="$ROOT/scripts/lib/review-paths.tsv"

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

tmp=$(tmpdir) || { echo "tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT

assert_has_icase() {
    local file=$1 label=$2 pattern=$3
    if grep -qiE -- "$pattern" "$file"; then
        pass "$label"
    else
        fail "$label (missing pattern: $pattern)"
    fi
}

assert_lacks_fixed() {
    local file=$1 label=$2 needle=$3
    if grep -qF -- "$needle" "$file"; then
        fail "$label (still contains: $needle)"
    else
        pass "$label"
    fi
}

for rel in .claude/commands/pr-check.md .agents/skills/pr-check/SKILL.md marketplace/plugins/himmel-ops/skills/pr-check/SKILL.md; do
    f="$ROOT/$rel"
    if [ -s "$f" ]; then
        pass "$rel: file exists and is non-empty"
    else
        fail "$rel: missing or empty"
        continue
    fi
    assert_lacks_fixed "$f" "$rel: no \$ARGUMENTS substitution surface" '$ARGUMENTS'
    for retired in 'scripts/cr/' 'chief-kit/' 'panel-first-pass.sh' 'clear-review-marker.sh' \
        'ledger-append.sh' 'write-verdicts.sh' 'review-round.sh' 'no_marker_review=yes'; do
        assert_lacks_fixed "$f" "$rel: does not name retired $retired" "$retired"
    done
    assert_has_icase "$f" "$rel: reviews against origin/<base>" 'origin/<base>'
    assert_has_icase "$f" "$rel: refuses default branch" 'refuse .*default branch'
    assert_has_icase "$f" "$rel: refuses detached HEAD" 'detached HEAD'
    assert_has_icase "$f" "$rel: has no review marker" 'no (review )?marker'
    assert_has_icase "$f" "$rel: finds reader/judge via plugin or HIMMEL_REPO" 'HIMMEL_REPO'
    assert_has_icase "$f" "$rel: mentions plugin path for reader/judge" 'plugin'
    assert_has_icase "$f" "$rel: uses user request as ticket in foreign repo" "user's request"
    assert_has_icase "$f" "$rel: reports same model family when only one is available" 'same model family'
    assert_has_icase "$f" "$rel: takes no arguments" 'no arguments'
done

for brief in reader judge; do
    f="$ROOT/.claude/agents/$brief.md"
    assert_has_icase "$f" "$brief: judges only the ticket and the diff" 'judge only this ticket and this diff'
    assert_has_icase "$f" "$brief: an older fault or a wish never holds the change" 'older fault, a wish.*`left over:`; it never holds the change'
    assert_has_icase "$f" "$brief: asks for nothing new" 'no new feature, no further guard, no extra test'
    assert_has_icase "$f" "$brief: stops at a large repair" 'more than a small repair inside the files of the diff'
done
assert_has_icase "$ROOT/.claude/agents/reader.md" "reader: another model, of another family when there is one" 'another model than the one who made it, of another family when one is available'
for f in "$ROOT/.claude/agents/reader.md" "$ROOT/templates/project-skills/chief/roles/reader.md"; do
    assert_has_icase "$f" "${f#"$ROOT"/}: takes every changed line once more" 'every changed line once more.*without being asked for is a plain finding'
    assert_has_icase "$f" "${f#"$ROOT"/}: names everything, then sorts it" 'sorting comes after, and leaves nothing out'
    assert_has_icase "$f" "${f#"$ROOT"/}: only left over lines are no reason to stop" 'write `none` first'
    assert_has_icase "$f" "${f#"$ROOT"/}: a place the change forgot stops it, also in another file" 'had to follow this change and did not is a plain line, also in a file the change does not touch'
    assert_has_icase "$f" "${f#"$ROOT"/}: a test that proves nothing and a loosened limit stop it" 'takes out or loosens that nobody asked for, and a test of this change that waits for seconds, shares a file with another, or has no row that would fail without this change'
done
assert_has_icase "$ROOT/.claude/agents/reader.md" "reader: the other spellings of a guard stop the change" 'other spellings of a guard an agent would type, from above, stay plain'

if diff -u "$CLAUDE_DRIVER" <(sed '/^name: pr-check$/d' "$CODEX_SKILL"); then
    pass "Codex and Claude give the same instructions"
else
    fail "Codex and Claude instructions differ"
fi

assert_has_icase "$CLAUDE_DRIVER" "reader checks repairs" 'one read-only reader from another model family.*rerun.*reader until it answers `none`'
assert_has_icase "$CLAUDE_DRIVER" "judge follows reader" 'after the reader answers `none`.*one read-only judge from another model family'
assert_has_icase "$CLAUDE_DRIVER" "judge repairs go back to reader" 'return to the reader.*judge again.*both answer `none` on the same HEAD'
assert_has_icase "$CLAUDE_DRIVER" "no desk, verdict paper or panel" 'no desk.*no verdict paper.*no critic panel'
assert_has_icase "$PLUGIN_SKILL" "plugin keeps reader then judge order" 'one read-only reader.*then run one read-only judge.*both answer `none`'
assert_has_icase "$PLUGIN_SKILL" "plugin skill: reads \$HIMMEL_REPO/.claude/commands/pr-check.md" '\$HIMMEL_REPO/\.claude/commands/pr-check\.md'
assert_lacks_fixed "$PLUGIN_SKILL" "plugin skill: no retired anchor_lane=adopter" 'anchor_lane=adopter'
assert_lacks_fixed "$PLUGIN_SKILL" "plugin skill: no retired Step 0 reference" 'Step 0'

driver_bytes=$(wc -c < "$CLAUDE_DRIVER" | tr -d '[:space:]')
if [ "$driver_bytes" -le 4000 ]; then
    pass ".claude/commands/pr-check.md: short driver ($driver_bytes <= 4000 bytes)"
else
    fail ".claude/commands/pr-check.md: driver too long ($driver_bytes > 4000 bytes)"
fi

codex_lines=$(wc -l < "$CODEX_SKILL" | tr -d '[:space:]')
if [ "$codex_lines" -le 100 ]; then
    pass ".agents/skills/pr-check/SKILL.md: short skill ($codex_lines <= 100 lines)"
else
    fail ".agents/skills/pr-check/SKILL.md: skill too long ($codex_lines > 100 lines)"
fi

if driver_out="$(bash "$ROOT/scripts/ci/check-doc-byte-budgets.sh" .claude/commands/pr-check.md 2>&1)"; then
    printf '%s\n' "$driver_out"
    pass "pr-check.md driver is within its byte budget"
else
    printf '%s\n' "$driver_out"
    fail "pr-check.md driver is over its byte budget"
fi

if sync_out="$(node "$ROOT/scripts/agents-md/skills.mjs" --check 2>&1)"; then
    pass "skills.mjs --check passes"
else
    fail "skills.mjs --check failed: $sync_out"
fi

if drift_out="$(bash "$ROOT/scripts/check-plugin-drift.sh" --manifest-only 2>&1)"; then
    pass "check-plugin-drift --manifest-only passes"
else
    fail "check-plugin-drift --manifest-only failed: $drift_out"
fi

for skill in "$CLAUDE_DRIVER" "$CODEX_SKILL" "$PLUGIN_SKILL"; do
    if slint_out="$(bash "$ROOT/scripts/lint/skill-lint.sh" "$skill" 2>&1)"; then
        pass "skill-lint passes on ${skill#"$ROOT/"}"
    else
        fail "skill-lint failed: $slint_out"
    fi
done

himmel_min="$tmp/himmel-no-old"
mkdir -p "$himmel_min/.claude/commands" "$himmel_min/.claude/agents" || exit 1
cp "$CLAUDE_DRIVER" "$himmel_min/.claude/commands/" || exit 1
cp "$ROOT/.claude/agents/reader.md" "$ROOT/.claude/agents/judge.md" "$himmel_min/.claude/agents/" || exit 1

foreign_origin="$tmp/foreign-origin.git"
foreign_repo="$tmp/foreign-repo"
fx() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$1" \
        -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false "${@:2}" >/dev/null
}
mkdir -p "$foreign_origin" "$foreign_repo" || exit 1
fx "$foreign_origin" init -q --bare -b trunk || exit 1
fx "$foreign_repo" init -q -b trunk || exit 1
fx "$foreign_repo" remote add origin "$foreign_origin" || exit 1
printf 'hello\n' > "$foreign_repo/app.txt"
fx "$foreign_repo" add app.txt || exit 1
fx "$foreign_repo" commit -q -m init || exit 1
fx "$foreign_repo" push -q -u origin trunk || exit 1
fx "$foreign_repo" remote set-head origin --auto || exit 1
fx "$foreign_repo" checkout -q -b feat/demo || exit 1
printf 'world\n' >> "$foreign_repo/app.txt"
fx "$foreign_repo" commit -qam change || exit 1

foreign_review() (
    cd "$foreign_repo" || exit 1
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
    export HIMMEL_REPO="$himmel_min"
    driver=$(sed -n 's|.*`$HIMMEL_REPO/\([^`]*pr-check.md\)`.*|\1|p' "$PLUGIN_SKILL")
    driver="$HIMMEL_REPO/$driver"
    [ -s "$driver" ] && [ -f "$driver" ] || exit 1
    for role in reader judge; do
        brief=$(sed -n 's|.*`$HIMMEL_REPO/\([^`]*/'"$role"'\.md\)`.*|\1|p' "$driver")
        [ -f "$HIMMEL_REPO/$brief" ] && [ -s "$HIMMEL_REPO/$brief" ] || exit 1
    done
    check=$(sed -n 's/^ *`\(branch=[^`]*\)`$/\1/p' "$driver")
    changes=$(sed -n 's/.*`\(git diff [^`]*\)`.*/\1/p' "$driver")
    [ -n "$check" ] && [ -n "$changes" ] || exit 1
    bash -c "$check" || exit 2
    bash -c "$changes"
)

if foreign_diff=$(foreign_review) && grep -qxF '+world' <<< "$foreign_diff" && [ ! -e "$foreign_repo/.git/cr-pending" ]; then
    pass "foreign repo: plugin resolves driver and briefs without old folders and reviews origin/trunk...HEAD without a marker"
else
    fail "foreign repo: failed to review the feature diff"
fi
fx "$foreign_repo" checkout -q trunk || exit 1
rc=0
foreign_review >/dev/null || rc=$?
if [ "$rc" -eq 2 ]; then pass "foreign repo: refused default branch trunk"; else fail "default branch not refused"; fi
fx "$foreign_repo" checkout -q --detach HEAD || exit 1
rc=0
foreign_review >/dev/null || rc=$?
if [ "$rc" -eq 2 ]; then pass "foreign repo: refused detached HEAD"; else fail "detached HEAD not refused"; fi

ps0_src="$ROOT/scripts/cr/pr-check-step0.sh"
if [ ! -f "$ps0_src" ]; then
    fail "scripts/cr/pr-check-step0.sh: file not found"
else
    grep_dot_pattern='^[[:space:]]*if himmel_repo=\$\(printenv HIMMEL_REPO \| grep \.\); then[[:space:]]*$'
    grep_dot_count=$(grep -c -E "$grep_dot_pattern" "$ps0_src")
    if [ "$grep_dot_count" -eq 1 ]; then
        pass "scripts/cr/pr-check-step0.sh: (ix) anchor assignment pipes printenv through 'grep .'"
    else
        fail "scripts/cr/pr-check-step0.sh: (ix) expected 1 'if himmel_repo=\$(printenv HIMMEL_REPO | grep .); then' line, found $grep_dot_count"
    fi

    ps0_out=$(HIMMEL_REPO="" bash -c '
        bash() { printf "STUB_BASH_CALLED:%s\n" "$*"; return 0; }
        . "'"$ps0_src"'"
    ' 2>&1)
    ps0_rc=$?
    ps0_hits=$(printf '%s' "$ps0_out" | grep 'STUB_BASH_CALLED')
    if [ "$ps0_rc" -eq 2 ] && [ -z "$ps0_hits" ]; then
        pass "scripts/cr/pr-check-step0.sh: (x) set-but-empty HIMMEL_REPO exits 2 without invoking bash"
    else
        fail "scripts/cr/pr-check-step0.sh: (x) set-but-empty HIMMEL_REPO did not exit 2 cleanly (rc=$ps0_rc, output: $ps0_out)"
    fi
fi

guard_list() {
    sed -n '/^cr_guarded="/,/"$/p' "$1" | sed 's/^cr_guarded="//; s/"$//' | tr ' ' '\n' | sed '/^$/d'
}
bad_lines() { grep -nvE '^[A-Za-z0-9._][A-Za-z0-9._/-]*$' "$1"; }
list_diff() {
    [ -s "$2" ] || { echo "no list in $2"; return; }
    guard_list "$1" | LC_ALL=C sort > "$tmp/ld-script"
    grep -qx 'scripts/cr' "$tmp/ld-script" || { echo "no list in $1"; return; }
    env LC_ALL=C sort "$2" > "$tmp/ld-copy"
    LC_ALL=C comm -23 "$tmp/ld-script" "$tmp/ld-copy" | sed 's/^/only in the script: /'
    LC_ALL=C comm -13 "$tmp/ld-script" "$tmp/ld-copy" | sed 's/^/only in the copy: /'
}

miss=$(list_diff "$CONTEXT" "$PATHS_FILE")
if [ -z "$miss" ]; then
    pass "(xiv) scripts/lib/review-paths.tsv holds the entries of cr_guarded"
else
    fail "(xiv) scripts/lib/review-paths.tsv and cr_guarded differ: $(tr '\n' ';' <<< "$miss")"
fi
if [ -L "$PATHS_FILE" ]; then
    fail "(xiv) review-paths.tsv is a symlink"
else
    pass "(xiv) review-paths.tsv is not a symlink"
fi
if [ -f "$PATHS_FILE" ]; then
    if bad=$(bad_lines "$PATHS_FILE"); then
        fail "(xiv) review-paths.tsv holds an invalid line: $bad"
    else
        pass "(xiv) every line of review-paths.tsv is one plain path"
    fi
else
    fail "(xiv) scripts/lib/review-paths.tsv is missing"
fi

for list in cr_guarded cr_pathspecs; do
    if [ "$list" = cr_guarded ]; then
        guarded_list=$(sed -n '/^cr_guarded="/,/"$/p' "$CONTEXT")
    else
        guarded_list=$(sed -n '/^cr_pathspecs=(/,/^[[:space:]]*.*)$/p' "$CONTEXT")
    fi
    if [ -n "$guarded_list" ] && ! grep -qE 'scripts/lanes/leg-(pr-open|burn)\.sh|scripts/handover/chief-kit/console-wait\.sh' <<< "$guarded_list"; then
        pass "$list: no retired launcher paths"
    else
        fail "$list: missing list or retired launcher path remains"
    fi
    for path in scripts/lanes/worker-pr-open.sh scripts/lanes/worker-burn.sh; do
        if grep -qF "$path" <<< "$guarded_list"; then
            pass "$list: still guards $path"
        else
            fail "$list: no longer guards $path"
        fi
    done
done

echo "test-pr-check-pair: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
