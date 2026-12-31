#!/usr/bin/env bash
# Promise: a pre-commit hook whose staged files do not touch its inputs exits early without running its full check, and still runs the full check when the index is empty or relevant files are staged.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
command -v pre-commit >/dev/null 2>&1 || { echo "pre-commit is required but not on PATH" >&2; exit 1; }
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

T="$(mktemp -d -t staged-exit.XXXXXX)" || { echo "mktemp failed" >&2; exit 1; }
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT

newrepo() {
    R="$T/$1"; rm -rf "$R"; mkdir -p "$R"
    if ! { git -C "$R" init -q && [ "$(git -C "$R" rev-parse --show-toplevel)" = "$(cd "$R" && pwd -P)" ] &&
        git -C "$R" config user.email t@t && git -C "$R" config user.name t; }; then
        echo "newrepo $1 setup failed" >&2; exit 1
    fi
}
commit() {
    if ! { git -C "$R" add -A -f && git -C "$R" commit -qm seed; }; then
        echo "commit setup failed in $R" >&2; exit 1
    fi
}
put() { mkdir -p "$R/$(dirname "$1")"; printf '%s\n' "$2" > "$R/$1"; }
reset_index() { git -C "$R" reset -q --hard; git -C "$R" clean -qfd; }

precommit_run() {
    local mode="$1" id="$2" cfg="$T/pc-$2.yaml"
    python3 -I - "$REPO_ROOT" "$id" "$cfg" <<'PY' || return 99
import sys, yaml
root, hid, out = sys.argv[1:4]
for repo in yaml.safe_load(open(root + "/scripts/hooks/fixtures/former-commit-checks.yaml"))["repos"]:
    for h in repo["hooks"]:
        if h["id"] == hid:
            h = dict(h, entry=h["entry"].replace("scripts/", root + "/scripts/"))
            yaml.safe_dump({"repos": [{"repo": "local", "hooks": [h]}]}, open(out, "w"))
            sys.exit(0)
sys.exit(1)
PY
    shift 2
    ( cd "$R" && PRE_COMMIT_HOME="$T/pchome" pre-commit run "$id" -c "$cfg" ${mode:+"$mode"} "$@" ) >"$T/out" 2>&1
}
precommit_all() { precommit_run --all-files "$1"; }
precommit_commit() { precommit_run "" "$1"; }
precommit_file() { precommit_run --files "$1" docs/new.md; }
expect_all_files() {
    local label="$1" id="$2" rc=0
    "${3:-precommit_all}" "$id" || rc=$?
    if [ "$rc" -eq 1 ] && grep -q 'Failed' "$T/out"; then pass "$label"; else fail "$label (rc=$rc, want 1 with a Failed hook): $(head -5 "$T/out")"; fi
}

expect_pass_run() {
    local label="$1" id="$2" rc=0
    precommit_commit "$id" || rc=$?
    if [ "$rc" -eq 0 ]; then pass "$label"; else fail "$label (rc=$rc, want 0): $(head -5 "$T/out")"; fi
}

expect() {
    local label="$1" want="$2" rc=0; shift 2
    ( cd "$R" && "$@" ) >"$T/out" 2>&1 || rc=$?
    if [ "$want" = nonzero ]; then
        if [ "$rc" -ne 0 ]; then pass "$label"; else fail "$label (rc=0, want nonzero): $(head -3 "$T/out")"; fi
    elif [ "$rc" -eq "$want" ]; then pass "$label"
    else fail "$label (rc=$rc, want $want): $(head -3 "$T/out")"; fi
}

echo "== uv-lock =="
G="$REPO_ROOT/scripts/hooks/check-uv-lock.sh"
newrepo uv
put pyproject.toml '[project]'; put keep.txt k; commit
expect "uv-lock: bare run on a clean index still runs the full check" nonzero bash "$G"
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "uv-lock: --staged skips an unrelated commit" 0 bash "$G" --staged
reset_index
put pyproject.toml "[project] $$"; git -C "$R" add pyproject.toml
expect "uv-lock: --staged runs on a matching edit" nonzero bash "$G" --staged
newrepo uvdel
put sub/pyproject.toml '[project]'; put sub/uv.lock lock; put keep.txt k; commit
git -C "$R" rm -q sub/uv.lock
expect "uv-lock: --staged runs on a staged deletion of uv.lock" nonzero bash "$G" --staged
newrepo uvall
put pyproject.toml '[project]'; put keep.txt k; commit
expect "uv-lock: --staged on an empty index runs the full check" nonzero bash "$G" --staged
expect_all_files "uv-lock: pre-commit run --all-files on a clean index does not silently pass" uv-lock-integrity
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect_all_files "uv-lock: pre-commit run --all-files with an unrelated file staged still checks the corpus" uv-lock-integrity
expect_pass_run "uv-lock: a commit-time run with only an unrelated file staged skips" uv-lock-integrity
newrepo uvdelpc
put sub/pyproject.toml '[project]'; put sub/uv.lock lock; put keep.txt k; commit
git -C "$R" rm -q sub/uv.lock
expect_all_files "uv-lock: a commit-time run that stages only the deletion of uv.lock still blocks" uv-lock-integrity precommit_commit

echo "== template-himmel-plugins =="
if command -v jq >/dev/null 2>&1 && [ "$(id -u)" -ne 0 ]; then
    G="$REPO_ROOT/scripts/hooks/check-template-himmel-plugins.sh"
    newrepo tpl
    put marketplace/.claude-plugin/marketplace.json '{}'; put docs/setup/settings-template.json '{}'; put keep.txt k; commit
    chmod 000 "$R/marketplace/.claude-plugin/marketplace.json"
    expect "template: bare run on a clean index still runs the full check" nonzero bash "$G"
    put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
    expect "template: --staged skips an unrelated commit" 0 bash "$G" --staged
    git -C "$R" reset -q; rm -f "$R/UNRELATED.txt"
    put docs/setup/settings-template.json '{"a":1}'; git -C "$R" add docs/setup/settings-template.json
    expect "template: --staged runs on a matching edit" nonzero bash "$G" --staged
    git -C "$R" reset -q; git -C "$R" checkout -q -- docs/setup/settings-template.json
    git -C "$R" rm -q --cached docs/setup/settings-template.json
    expect "template: --staged runs on a staged deletion" nonzero bash "$G" --staged
    reset_index
    expect "template: --staged on an empty index runs the full check" nonzero bash "$G" --staged
else
    echo "  SKIP: needs jq and a non-root user"
fi

echo "== removal-ratchets =="
G="$REPO_ROOT/scripts/ci/check-removal-ratchets.sh"
newrepo rr
put scripts/one-shot/x.sh a; put scripts/lint/test-no-foo.sh b; put .pre-commit-config.yaml c; put keep.txt k; commit
expect "ratchets: bare run on a clean index still runs the full check" nonzero bash "$G" --root "$T/not-a-repo"
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "ratchets: --staged skips an unrelated commit" 0 bash "$G" --staged --root "$T/not-a-repo"
reset_index
put scripts/one-shot/x.sh edit; git -C "$R" add scripts/one-shot/x.sh
expect "ratchets: --staged runs on a matching edit" nonzero bash "$G" --staged --root "$T/not-a-repo"
reset_index
git -C "$R" rm -q scripts/lint/test-no-foo.sh
expect "ratchets: --staged runs on a staged deletion of a test-no-*.sh" nonzero bash "$G" --staged --root "$T/not-a-repo"
reset_index
expect "ratchets: --staged on an empty index runs the full check" nonzero bash "$G" --staged --root "$T/not-a-repo"
put scripts/hooks/h.sh h; git -C "$R" add scripts/hooks/h.sh
expect "ratchets: --staged runs on a staged scripts/hooks file" nonzero bash "$G" --staged --root "$T/not-a-repo"
reset_index
put scripts/lint/test-other.sh t; git -C "$R" add scripts/lint/test-other.sh
expect "ratchets: --staged runs on a staged test-*.sh" nonzero bash "$G" --staged --root "$T/not-a-repo"
reset_index
put scripts/ci/check-removal-ratchets.sh g; git -C "$R" add scripts/ci/check-removal-ratchets.sh
expect "ratchets: --staged runs on the gate itself" nonzero bash "$G" --staged --root "$T/not-a-repo"
reset_index

echo "== check-rule-tags =="
G="$REPO_ROOT/scripts/lint/check-rule-tags.sh"
newrepo rt
put CLAUDE.md '- a rule'; put docs/handover/chief-template.md '- a rule'; put keep.txt k; commit
printf 'n\n' > "$T/names.txt"; printf -- '- untagged rule\n' > "$T/bad.md"
expect "rule-tags: bare run on a clean index still runs the full check" 1 bash "$G" --enforced-list "$T/names.txt" "$T/bad.md"
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "rule-tags: --staged skips an unrelated commit" 0 bash "$G" --staged --enforced-list "$T/names.txt" "$T/bad.md"
reset_index
put CLAUDE.md "- edited"; git -C "$R" add CLAUDE.md
expect "rule-tags: --staged runs on a matching edit" 1 bash "$G" --staged --enforced-list "$T/names.txt" "$T/bad.md"
reset_index
git -C "$R" rm -q docs/handover/chief-template.md
expect "rule-tags: --staged runs on a staged deletion" 1 bash "$G" --staged --enforced-list "$T/names.txt" "$T/bad.md"
reset_index
expect "rule-tags: --staged on an empty index runs the full check" 1 bash "$G" --staged --enforced-list "$T/names.txt" "$T/bad.md"

echo "== hud-drift =="
G="$REPO_ROOT/scripts/statusline/check-hud-drift.sh"
HUD=marketplace/plugins/claude-hud
newrepo hud
: > "$R/.himmel-dev"
put "$HUD/dist/index.js" x; put "$HUD/a.js" a; put keep.txt k
printf 'pinned_commit: deadbeef\nvendored_tree_hash: __SET_BY_check-hud-drift.sh__\n' > "$R/$HUD/VENDORED.md"
commit
expect "hud: bare run on a clean index still runs the full check" nonzero bash "$G"
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "hud: --staged skips an unrelated commit" 0 bash "$G" --staged
git -C "$R" reset -q; rm -f "$R/UNRELATED.txt"
put "$HUD/a.js" edited; git -C "$R" add "$HUD/a.js"
expect "hud: --staged runs on a matching edit" nonzero bash "$G" --staged
git -C "$R" reset -q --hard
git -C "$R" rm -q "$HUD/a.js"
expect "hud: --staged runs on a staged deletion" nonzero bash "$G" --staged
reset_index
expect "hud: --staged on an empty index runs the full check" nonzero bash "$G" --staged
expect_all_files "hud: pre-commit run --all-files on a clean index does not silently pass" hud-drift
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect_all_files "hud: pre-commit run --all-files with an unrelated file staged still checks the corpus" hud-drift

echo "== cr-best-effort =="
G="$REPO_ROOT/scripts/hooks/check-cr-best-effort.sh"
BAD="$(grep -m1 '^4\. ' "$REPO_ROOT/scripts/hooks/test-check-cr-best-effort.sh")"
[ -n "$BAD" ] || { echo "FAIL the refused sentence is gone from test-check-cr-best-effort.sh" >&2; exit 1; }
newrepo cr
put docs/old.md "$BAD"; put docs/new.md fine; put keep.txt k; put .pre-commit-config.yaml c; commit
expect "cr: bare run scans every tracked file" 1 bash "$G"
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "cr: --staged skips an unrelated commit and does not rescan the corpus" 0 bash "$G" --staged
reset_index
put docs/new.md "$BAD"; git -C "$R" add docs/new.md
expect "cr: --staged runs on a staged violating edit" 1 bash "$G" --staged
put docs/new.md 'fixed in the worktree only'
expect "cr: --staged judges the staged blob, not the working tree" 1 bash "$G" --staged
reset_index
put 'docs/a"b.md' "$BAD"; git -C "$R" add 'docs/a"b.md'
expect "cr: a quoted staged name still blocks" 1 bash "$G" --staged
reset_index
put docs/new.md 'staged clean'; git -C "$R" add docs/new.md; put docs/new.md "$BAD"
expect "cr: --staged ignores a dirty working tree" 0 bash "$G" --staged
put docs/old.md fine
expect_all_files "cr: --files sees unstaged edits to a staged path" cr-best-effort precommit_file
grep -Fq 'docs/new.md:' "$T/out" || fail "cr: the explicit file was not reported"
reset_index
put .pre-commit-config.yaml c2; git -C "$R" add .pre-commit-config.yaml
expect "cr: staging .pre-commit-config.yaml falls back to the full scan" 1 bash "$G" --staged
reset_index
expect "cr: --staged on an empty index runs the full scan" 1 bash "$G" --staged
expect_all_files "cr: pre-commit run --all-files on a clean index does not silently pass" cr-best-effort
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect_all_files "cr: pre-commit run --all-files with an unrelated file staged still scans every tracked file" cr-best-effort
reset_index
put docs/new.md "$BAD"; git -C "$R" add docs/new.md
expect_all_files "cr: a commit-time run with a staged violating edit blocks" cr-best-effort precommit_commit

echo "== check-plugin-drift --bump-required =="
G="$REPO_ROOT/scripts/check-plugin-drift.sh"
PL=marketplace/plugins/foo
newrepo pd
put "$PL/.claude-plugin/plugin.json" '{"name":"foo","version":"1.0.0"}'; put "$PL/skills/s/SKILL.md" s; put keep.txt k; commit
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "drift: unrelated commit exits 0" 0 bash "$G" --bump-required --staged
( cd "$R" && bash -x "$G" --bump-required --staged ) > "$T/trace" 2>&1
if grep -q 'vm-mode.sh' "$T/trace"; then fail "drift: unrelated commit still loads vm-mode.sh"; else pass "drift: unrelated commit skips the vm-mode load"; fi
if grep -q 'no plugin files changed' "$T/out"; then pass "drift: unrelated commit reports no plugin files changed"; else fail "drift: no-plugin message missing: $(head -3 "$T/out")"; fi
git -C "$R" reset -q; rm -f "$R/UNRELATED.txt"
git -C "$R" rm -q "$PL/skills/s/SKILL.md"
expect "drift: a staged plugin deletion without a bump still fails" nonzero bash "$G" --bump-required --staged
reset_index
( cd "$R" && bash -x "$G" --bump-required --staged ) > "$T/trace" 2>&1
if grep -q 'vm-mode.sh' "$T/trace"; then pass "drift: --staged on an empty index runs the full check"; else fail "drift: --staged on an empty index took the early exit"; fi

echo "== precommit-staged-gate =="
W="$REPO_ROOT/scripts/hooks/precommit-staged-gate.sh"
newrepo gate
put a.txt a; put b.txt b; commit
printf '#!/usr/bin/env bash\necho "ARGS:$*"\n' > "$T/echo.sh"
expect_out() { if grep -q "$2" "$T/out"; then pass "$1"; else fail "$1: $(cat "$T/out")"; fi; }
put UNRELATED.txt x; git -C "$R" add UNRELATED.txt
expect "gate: no filenames keeps --staged" 0 bash "$W" bash "$T/echo.sh" --staged --
expect_out "gate: no filenames passes --staged through" 'ARGS:--staged$'
expect "gate: filenames that are all staged keep --staged" 0 bash "$W" bash "$T/echo.sh" --staged -- UNRELATED.txt
expect_out "gate: all-staged filenames pass --staged through" 'ARGS:--staged$'
expect "gate: a filename that is not staged drops --staged" 0 bash "$W" bash "$T/echo.sh" --staged -- UNRELATED.txt a.txt
expect_out "gate: unstaged filename runs the full check" 'ARGS:$'
reset_index
expect "gate: filenames with an empty index drop --staged" 0 bash "$W" bash "$T/echo.sh" --staged -- a.txt
expect_out "gate: empty index runs the full check" 'ARGS:$'
expect "gate: a missing -- terminator is a usage error" 2 bash "$W" bash "$T/echo.sh" --staged
expect "gate: the wrapped command's exit code is returned" 7 bash "$W" bash -c 'exit 7' --staged --

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
