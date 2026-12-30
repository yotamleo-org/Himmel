#!/usr/bin/env bash
# test-publish-graph-channel.sh — publish-graph-channel.sh pushing through the REAL installed pre-push chain (pre-commit shim, pre-push.legacy, the repo's pre-push entries); no model call.
# Fixture: a primary checkout with copies of the real hook scripts, a linked worktree and a local bare origin; gitleaks and the alert sender are stubbed through the script's seams.
# Rows: first and second publish land, an unchanged graph is not pushed, other branch/ref/mixed pushes stay refused, and a refusal is named once in the output and the alert.

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
PUBLISH="$HERE/publish-graph-channel.sh"

command -v pre-commit >/dev/null 2>&1 || { echo "SKIP: pre-commit not installed"; exit 0; }
REAL_GITLEAKS="$(command -v gitleaks || true)"

unset BRANCH_NAME_OK PUSH_FOREIGN_REF_OK SKIP_CR PRE_COMMIT PRE_COMMIT_REMOTE_BRANCH PRE_COMMIT_TO_REF PRE_COMMIT_FROM_REF
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR
unset GRAPH_CHANNEL_SIZE_LIMIT GRAPH_CHANNEL_SIZE_WARN GRAPH_CHANNEL_UNPACK_LIMIT

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-publish-channel.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"

pass=0 fail=0
ok()  { pass=$((pass + 1)); echo "  PASS: $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
has() { grep -qF -- "$1" <<< "$2"; }
check_has()   { if has "$2" "$3"; then ok "$1"; else bad "$1 — expected '$2', got: $3"; fi; }
check_lacks() { if has "$2" "$3"; then bad "$1 — must not contain '$2', got: $3"; else ok "$1"; fi; }
check_eq()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — expected '$2', got '$3'"; fi; }
gitq() { git -c user.email=t@test.test -c user.name=Test "$@"; }

BARE="$TMP/origin.git"
PRIMARY="$TMP/primary"
WT="$TMP/wt"
git init --quiet --bare "$BARE"
git init --quiet --initial-branch=main "$PRIMARY"
mkdir -p "$PRIMARY/scripts"
cp -R "$REPO_ROOT/scripts/hooks" "$REPO_ROOT/scripts/lib" "$REPO_ROOT/scripts/guardrails" "$REPO_ROOT/scripts/cr" \
      "$REPO_ROOT/scripts/ci" "$REPO_ROOT/scripts/testing" "$REPO_ROOT/scripts/lint" "$PRIMARY/scripts/"
cat > "$PRIMARY/.pre-commit-config.yaml" <<'YAML'
repos:
  - repo: local
    hooks:
      - {id: no-push-to-main, name: no-push-to-main, language: system, entry: bash scripts/hooks/check-push-target.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: no-new-hardcoded-env-values, name: no-new-hardcoded-env-values, language: system, entry: bash scripts/ci/check-hardcoded-env-values.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: added-unwired-check, name: added-unwired-check, language: system, entry: bash scripts/testing/check-added-unwired.sh --branch-diff, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: code-review-before-push, name: code-review-before-push, language: system, entry: bash scripts/hooks/check-cr-before-push.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: no-force-push, name: no-force-push, language: system, entry: bash scripts/hooks/check-no-force-push.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: platforms-tested, name: platforms-tested, language: system, entry: bash scripts/hooks/check-platforms-tested.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: doc-guard-push, name: doc-guard-push, language: system, entry: bash scripts/hooks/check-doc-guard.sh --pre-push, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: template-version-push, name: template-version-push, language: system, entry: bash scripts/hooks/check-template-version.sh --pre-push, pass_filenames: false, always_run: true, stages: [pre-push]}
      - {id: security-reviewed, name: security-reviewed, language: system, entry: bash scripts/hooks/check-security-reviewed.sh, pass_filenames: false, always_run: true, stages: [pre-push]}
YAML
hook_block() { awk -v id="      - id: $1" '$0 == id { f = 1 } f && /^$/ { exit } f' "$REPO_ROOT/scripts/hooks/fixtures/former-commit-checks.yaml"; }
for id in no-tmp-literal comment-gates-push test-ratchet-push host-file-read-sinks-push; do
    block="$(hook_block "$id")"
    [ -n "$block" ] || { echo "FAIL: no $id entry in .pre-commit-config.yaml"; exit 1; }
    printf '%s\n' "$block" >> "$PRIMARY/.pre-commit-config.yaml"
done
printf '# alpha\n' > "$PRIMARY/alpha.md"
gitq -C "$PRIMARY" add -A
gitq -C "$PRIMARY" commit --quiet -m "chore: seed"
gitq -C "$PRIMARY" remote add origin "$BARE"
gitq -C "$PRIMARY" push --quiet origin HEAD:refs/heads/main 2>/dev/null
SEED_SHA="$(git -C "$PRIMARY" rev-parse HEAD)"

gitq -C "$PRIMARY" worktree add -q -b feat/work "$WT"
printf 'x\n' > "$WT/work.txt"
gitq -C "$WT" add -A
gitq -C "$WT" commit --quiet -m "feat: work"

(cd "$PRIMARY" && bash scripts/hooks/install-cr-pre-push-legacy.sh >/dev/null && pre-commit install --hook-type pre-push >/dev/null 2>&1)
SHIM="$PRIMARY/.git/hooks/pre-push"
cp "$SHIM" "$TMP/shim.saved"

printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/gitleaks"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/alerts.log"\n' "$TMP" > "$TMP/alert"
chmod +x "$TMP/gitleaks" "$TMP/alert"
export GRAPH_CHANNEL_GITLEAKS="$TMP/gitleaks" GRAPH_CHANNEL_ALERT="$TMP/alert"

REAL_GIT="$(command -v git)"
mkdir -p "$TMP/bin"
printf '#!/usr/bin/env bash\ncase "$*" in *" push "*force-with-lease=refs/heads/graph-data*) printf "%%s\\n" "$*" >> "%s/pushes.log";; esac\nexec "%s" "$@"\n' "$TMP" "$REAL_GIT" > "$TMP/bin/git"
chmod +x "$TMP/bin/git"
export PATH="$TMP/bin:$PATH"

SRC="$TMP/src"
mkdir -p "$SRC"
printf '{"nodes":[],"edges":[],"built_at_commit":"%s"}\n' "$SEED_SHA" > "$SRC/graph.json"
printf '# GRAPH_REPORT\n' > "$SRC/GRAPH_REPORT.md"
printf '{"alpha.md":{"mtime":0}}\n' > "$SRC/manifest.json"
printf '{"version":1,"files":{"alpha.md":"x"}}\n' > "$SRC/semantic-manifest.json"

run_publish() { PUB_RC=0; PUB_OUT="$(bash "$PUBLISH" --src "$SRC" --repo "$WT" --remote "$BARE" 2>&1)" || PUB_RC=$?; }
tip() { git -C "$BARE" rev-parse --verify --quiet refs/heads/graph-data 2>/dev/null || echo none; }
alerts() { cat "$TMP/alerts.log" 2>/dev/null; }
count_in() { grep -o -- "$1" <<< "$2" | wc -l | tr -d ' '; }
orphan() { GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p@x.invalid GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p@x.invalid \
    git -C "$WT" commit-tree "$(git -C "$WT" rev-parse "$SEED_SHA^{tree}")" -m "$1"; }

echo "first and second publish through the whole chain"
: > "$TMP/alerts.log"
run_publish
check_eq "first publish rc 0" 0 "$PUB_RC"
FIRST_TIP="$(tip)"
if [ "$FIRST_TIP" != none ]; then ok "graph-data now exists on the remote"; else bad "graph-data absent after the first publish: $PUB_OUT"; fi
printf '{"nodes":[],"edges":[],"built_at_commit":"%s","rev":2}\n' "$SEED_SHA" > "$SRC/graph.json"
run_publish
check_eq "second publish rc 0" 0 "$PUB_RC"
if [ "$FIRST_TIP" != none ] && [ "$(tip)" != "$FIRST_TIP" ]; then ok "the second publish moved the tip"; else bad "tip did not move: $PUB_OUT"; fi
check_eq "the publisher pushed twice" 2 "$(wc -l < "$TMP/pushes.log" | tr -d ' ')"
AWK_RC=0
BAD_PUSHES="$(awk '{ for (i = 1; i <= NF; i++) if ($i == "push") break; n = NF - i
    if (n != 4 || $NF !~ /^[0-9a-f]{40}:refs\/heads\/graph-data$/) print }' "$TMP/pushes.log")" || AWK_RC=$?
check_eq "the push check read the logged pushes" 0 "$AWK_RC"
check_eq "each publisher push names one remote and one refspec, the literal graph-data ref" "" "$BAD_PUSHES"

echo "graph.json is published without blanks, with the same data"
printf '{"nodes": [{"id": "a", "label": "one, two: three"}], "edges": [], "built_at_commit": "%s"}\n' "$SEED_SHA" > "$SRC/graph.json"
cp "$SRC/graph.json" "$TMP/spaced.json"
run_publish
check_eq "a graph with blanks publishes rc 0" 0 "$PUB_RC"
published() { git -C "$BARE" cat-file blob refs/heads/graph-data:graph.json; }
check_eq "the published bytes lose only the blanks between items" \
    "{\"nodes\":[{\"id\":\"a\",\"label\":\"one, two: three\"}],\"edges\":[],\"built_at_commit\":\"$SEED_SHA\"}" "$(published)"
if published | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin) != json.load(open(sys.argv[1])))' "$TMP/spaced.json"; then
    ok "the published graph equals the source as data"
else
    bad "the published graph differs from the source as data"
fi
if cmp -s "$SRC/graph.json" "$TMP/spaced.json"; then ok "the source graph.json is left as it was"; else bad "the publisher rewrote the source graph.json"; fi

echo "the graph is published packed and plain, with checksums"
on_branch() { git -C "$BARE" ls-tree --name-only refs/heads/graph-data | tr '\n' ' '; }
check_eq "the branch carries both forms" "GRAPH_REPORT.md built_at_commit graph.json graph.json.gz graph.json.sha256 manifest.json " "$(on_branch)"
packed_ok() {
    git -C "$BARE" cat-file blob refs/heads/graph-data:graph.json.gz > "$TMP/packed.gz"
    git -C "$BARE" cat-file blob refs/heads/graph-data:graph.json.sha256 > "$TMP/sums"
    python3 -c 'import gzip,hashlib,sys
body = open(sys.argv[1], "rb").read()
raw = gzip.decompress(body)
want = "%s  graph.json.gz\n%s  graph.json\n" % (hashlib.sha256(body).hexdigest(), hashlib.sha256(raw).hexdigest())
no_time_no_name = body[3:8] == bytes(5)
sys.exit(0 if no_time_no_name and want == open(sys.argv[2]).read() else 1)' "$TMP/packed.gz" "$TMP/sums"
}
if packed_ok; then ok "the checksums match and the packing holds no time and no name"; else bad "packed file or checksums wrong"; fi
if python3 -c 'import gzip,sys; sys.stdout.buffer.write(gzip.decompress(open(sys.argv[1], "rb").read()))' "$TMP/packed.gz" | cmp -s - <(published); then
    ok "the packed file unpacks to the plain one"
else
    bad "the packed file differs from the plain one"
fi

echo "a write error at the last flush publishes nothing"
mkdir -p "$TMP/full-disk"
cat > "$TMP/full-disk/sitecustomize.py" <<'PY'
import builtins, errno, io, os
real_open = builtins.open
class Full(io.FileIO):
    def write(self, data):
        raise OSError(errno.ENOSPC, "No space left on device")
def opener(file, mode="r", *args, **kwargs):
    if mode == "wb" and str(file).endswith("/" + os.environ.get("FULL_FILE", "graph.json")):
        return io.BufferedWriter(Full(file, "w"))
    return real_open(file, mode, *args, **kwargs)
builtins.open = opener
PY
FLUSH_TIP="$(tip)"
printf '{"nodes": [], "edges": [], "built_at_commit": "%s", "rev": "flush"}\n' "$SEED_SHA" > "$SRC/graph.json"
FULL_FILE=graph.json PYTHONPATH="$TMP/full-disk" run_publish
check_eq "a failed flush is refused rc 2" 2 "$PUB_RC"
check_has "the refusal says the graph was not written" "graph.json could not be written without blanks" "$PUB_OUT"
check_eq "a failed flush leaves the published graph" "$FLUSH_TIP" "$(tip)"
for full in graph.json.gz graph.json.sha256; do
    FULL_FILE="$full" PYTHONPATH="$TMP/full-disk" run_publish
    check_eq "a failed flush of $full is refused rc 2" 2 "$PUB_RC"
    check_has "$full: the refusal says the graph was not packed" "graph.json could not be packed" "$PUB_OUT"
    check_eq "a failed flush of $full leaves the published graph" "$FLUSH_TIP" "$(tip)"
done

echo "a host-path search that fails publishes nothing"
mkdir -p "$TMP/grep-err"
printf '%s\n' '#!/bin/sh' 'case "$*" in *var/folders*/graph.json) exit 2 ;; esac' "exec '$(command -v grep)' \"\$@\"" > "$TMP/grep-err/grep"
chmod +x "$TMP/grep-err/grep"
SEARCH_TIP="$(tip)"
printf '{"nodes": [], "edges": [], "built_at_commit": "%s", "rev": "search"}\n' "$SEED_SHA" > "$SRC/graph.json"
PATH="$TMP/grep-err:$PATH" run_publish
check_eq "a failed host-path search is refused rc 4" 4 "$PUB_RC"
check_has "the refusal says the file was not searched" "file=graph.json rule=host-path-error" "$PUB_OUT"
check_eq "a failed host-path search leaves the published graph" "$SEARCH_TIP" "$(tip)"

echo "a graph the updater would not unpack is not published"
UNPACK_TIP="$(tip)"
printf '{"nodes": [], "edges": [], "built_at_commit": "%s", "rev": "unpack"}\n' "$SEED_SHA" > "$SRC/graph.json"
GRAPH_CHANNEL_UNPACK_LIMIT=10 run_publish
check_eq "a graph above the unpack limit is refused rc 2" 2 "$PUB_RC"
check_has "the refusal names the unpack limit" "file=graph.json rule=unpack-limit" "$PUB_OUT"
check_eq "a graph above the unpack limit leaves the published one" "$UNPACK_TIP" "$(tip)"
PUB_CAP="$(sed -n 's/^UNPACK_LIMIT=.*:-\([0-9][0-9]*\)}"$/\1/p' "$PUBLISH")"
UPD_CAP="$(sed -n 's/.*HIMMEL_UPDATE_GRAPH_MAX_BYTES:-\([0-9][0-9]*\)}.*/\1/p' "$(dirname "$PUBLISH")/../himmel-update.sh")"
if [ -n "$UPD_CAP" ] && [ "$PUB_CAP" = "$UPD_CAP" ]; then ok "the publisher and the updater hold the same unpack limit"; else bad "unpack limits differ: publisher '$PUB_CAP', updater '$UPD_CAP'"; fi

echo "the size limit and the warning, set low"
SIZE_TIP="$(tip)"
SIZE_PUSHES="$(wc -l < "$TMP/pushes.log" | tr -d ' ')"
printf '{"nodes": [], "edges": [], "built_at_commit": "%s", "pad": "%s"}\n' "$SEED_SHA" "$(head -c 3000 /dev/urandom | base64 | tr -d '\n')" > "$SRC/graph.json"
: > "$TMP/alerts.log"
GRAPH_CHANNEL_SIZE_LIMIT=1000 run_publish
check_eq "a packed graph above the limit is refused rc 2" 2 "$PUB_RC"
check_has "the refusal names the file and the rule" "file=graph.json.gz rule=size-limit" "$PUB_OUT"
check_has "the refusal names the limit" "above the limit of 1000 bytes" "$PUB_OUT"
check_has "the refusal raises an alert" "fail graph-channel-publish" "$(alerts)"
check_has "the alert names the file and the limit" "is above the limit of 1000 bytes" "$(alerts)"
check_eq "a refused graph leaves the published one" "$SIZE_TIP" "$(tip)"
check_eq "a refused graph is not pushed" "$SIZE_PUSHES" "$(wc -l < "$TMP/pushes.log" | tr -d ' ')"
GRAPH_CHANNEL_SIZE_WARN=1000 run_publish
check_eq "a graph above the warning size publishes rc 0" 0 "$PUB_RC"
check_has "it publishes with a warning" "WARNING graph.json is $(published | wc -c | tr -d ' ') bytes" "$PUB_OUT"
if [ "$(tip)" != "$SIZE_TIP" ]; then ok "the warned graph is on the branch"; else bad "the warned graph was not pushed: $PUB_OUT"; fi
GRAPH_CHANNEL_SIZE_LIMIT="$(published | wc -c | tr -d ' ')" run_publish
check_eq "a graph exactly at the limit is not refused" 0 "$PUB_RC"
check_has "a graph exactly at the limit stays published plain" " graph.json " "$(on_branch)"
AT_SIZE="$(published | wc -c | tr -d ' ')"
GRAPH_CHANNEL_SIZE_WARN="$AT_SIZE" run_publish
check_has "a graph exactly at the warning size warns" "WARNING graph.json is $AT_SIZE bytes" "$PUB_OUT"
PLAIN_LIMIT="$(($(published | wc -c) - 1))"
GRAPH_CHANNEL_SIZE_LIMIT="$PLAIN_LIMIT" run_publish
check_eq "a plain graph above the limit publishes rc 0" 0 "$PUB_RC"
check_eq "only the packed graph goes up" "GRAPH_REPORT.md built_at_commit graph.json.gz graph.json.sha256 manifest.json " "$(on_branch)"
check_has "the message says so" "above the limit of $PLAIN_LIMIT bytes: it is left out and graph.json.gz stands for it" "$PUB_OUT"
run_publish

echo "the same graph again is not pushed, a changed one is"
SAME_TIP="$(tip)"
SAME_PUSHES="$(wc -l < "$TMP/pushes.log" | tr -d ' ')"
check_eq "the six publishes that changed the branch were pushed and logged" 6 "$SAME_PUSHES"
: > "$TMP/alerts.log"
GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" run_publish
check_eq "an unchanged publish rc 0" 0 "$PUB_RC"
check_eq "an unchanged publish leaves the tip where it was" "$SAME_TIP" "$(tip)"
check_has "an unchanged publish says so" "publish-graph-channel: graph-data unchanged at $SAME_TIP (built at $SEED_SHA)" "$PUB_OUT"
check_lacks "an unchanged publish does not claim a publish" "published graph-data" "$PUB_OUT"
check_eq "an unchanged publish runs no push" "$SAME_PUSHES" "$(wc -l < "$TMP/pushes.log" | tr -d ' ')"
check_has "an unchanged publish clears the alert" "clear graph-channel-publish" "$(alerts)"
printf '{"nodes":[],"edges":[],"built_at_commit":"%s","rev":3}\n' "$SEED_SHA" > "$SRC/graph.json"
run_publish
check_eq "a changed graph.json rc 0" 0 "$PUB_RC"
if [ "$(tip)" != "$SAME_TIP" ]; then ok "a changed graph.json with the same built_at_commit moves the tip"; else bad "tip did not move for a changed graph.json: $PUB_OUT"; fi
check_has "a changed graph.json is published" "publish-graph-channel: published graph-data $(tip) (built at $SEED_SHA)" "$PUB_OUT"

REPLACED_TIP="$(tip)"
git -C "$WT" replace "$REPLACED_TIP" "$SAME_TIP"
printf '{"nodes":[],"edges":[],"built_at_commit":"%s","rev":2}\n' "$SEED_SHA" > "$SRC/graph.json"
run_publish
git -C "$WT" replace -d "$REPLACED_TIP" >/dev/null
check_eq "a publish past a replaced tip rc 0" 0 "$PUB_RC"
if [ "$(tip)" != "$REPLACED_TIP" ]; then ok "a replacement object does not make a changed graph look unchanged"; else bad "a replaced tip skipped the publish: $PUB_OUT"; fi

OTHER="$TMP/other"
git init --quiet "$OTHER"
OTHER_TIP="$(tip)"
PUB_RC=0; PUB_OUT="$(GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" \
    bash "$PUBLISH" --src "$SRC" --repo "$OTHER" --remote "$BARE" 2>&1)" || PUB_RC=$?
check_eq "an unchanged publish from a checkout without the tip rc 0" 0 "$PUB_RC"
check_eq "an unchanged publish from a checkout without the tip leaves the tip where it was" "$OTHER_TIP" "$(tip)"
check_has "an unchanged publish from a checkout without the tip says so" "graph-data unchanged at $OTHER_TIP" "$PUB_OUT"

echo "controls: the flags the publisher sets reach nothing else"
BAD_RC=0
BAD_OUT="$(git -C "$WT" push origin HEAD:refs/heads/Bad_Name 2>&1)" || BAD_RC=$?
if [ "$BAD_RC" -ne 0 ]; then ok "a badly named new branch is refused"; else bad "a badly named new branch was pushed"; fi
check_has "it is refused by the branch-name gate" "branch name 'Bad_Name' is not allowed for a new branch" "$BAD_OUT"

FOREIGN_RC=0
FOREIGN_OUT="$(git -C "$WT" push origin "$SEED_SHA:refs/heads/feat/foreign" 2>&1)" || FOREIGN_RC=$?
if [ "$FOREIGN_RC" -ne 0 ]; then ok "a ref that is not the worktree HEAD is refused"; else bad "a foreign ref was pushed"; fi
check_has "it is refused by the foreign-ref gate" "check-cr-before-push: refusing" "$FOREIGN_OUT"

PUSH_FOREIGN_REF_OK=1 SKIP_CR=1 git -C "$WT" push -q origin HEAD:refs/heads/feat/exists >/dev/null 2>&1
EXISTS_TIP="$(git -C "$BARE" rev-parse --verify --quiet refs/heads/feat/exists || echo none)"
if [ "$EXISTS_TIP" != none ]; then ok "feat/exists is on the remote for the update control"; else bad "could not seed feat/exists"; fi
ORPH1="$(orphan one)"
ORPH_RC=0
ORPH_OUT="$(BRANCH_NAME_OK=1 PUSH_FOREIGN_REF_OK=1 SKIP_CR=1 git -C "$WT" push --force origin "$ORPH1:refs/heads/feat/exists" 2>&1)" || ORPH_RC=$?
if [ "$ORPH_RC" -ne 0 ]; then ok "a parentless commit on an existing other ref is refused even with all three flags"; else bad "a parentless commit updated feat/exists: $ORPH_OUT"; fi
check_has "it is refused by the hardcoded-environment gate" "check-hardcoded-env-values: git diff failed" "$ORPH_OUT"
check_eq "feat/exists did not move" "$EXISTS_TIP" "$(git -C "$BARE" rev-parse --verify --quiet refs/heads/feat/exists || echo none)"
printf '%s\n' "$ORPH_OUT" | sed 's/^/    | /'

GD_TIP="$(tip)"
ORPH2="$(orphan two)"; ORPH3="$(orphan three)"
MIX_RC=0
MIX_OUT="$(BRANCH_NAME_OK=1 git -C "$WT" push origin "$ORPH2:refs/heads/graph-data" "$ORPH3:refs/heads/feat/mixed" 2>&1)" || MIX_RC=$?
if [ "$MIX_RC" -ne 0 ]; then ok "a mixed push of graph-data and another ref is refused"; else bad "a mixed push got through: $MIX_OUT"; fi
check_eq "graph-data did not move" "$GD_TIP" "$(tip)"
if git -C "$BARE" rev-parse --verify --quiet refs/heads/feat/mixed >/dev/null; then bad "feat/mixed reached the remote"; else ok "feat/mixed is absent from the remote"; fi
MIX2_RC=0
MIX2_OUT="$(BRANCH_NAME_OK=1 git -C "$WT" push origin "$ORPH3:refs/heads/feat/mixed" "$ORPH2:refs/heads/graph-data" 2>&1)" || MIX2_RC=$?
if [ "$MIX2_RC" -ne 0 ]; then ok "the same mixed push with the other ref first is refused"; else bad "a mixed push (other ref first) got through: $MIX2_OUT"; fi
check_eq "graph-data did not move (other ref first)" "$GD_TIP" "$(tip)"
if git -C "$BARE" rev-parse --verify --quiet refs/heads/feat/mixed >/dev/null; then bad "feat/mixed reached the remote (other ref first)"; else ok "feat/mixed is absent from the remote (other ref first)"; fi

echo "comment-gates-push skips only a parentless tip bound for graph-data"
GATE="$(hook_block comment-gates-push | awk '/^        pass_filenames:/ { f = 0 } f { sub(/^ +/, ""); printf "%s ", $0 } /^        entry: >-$/ { f = 1 }')"
gate() { GATE_RC=0; GATE_OUT="$(cd "$WT" && PRE_COMMIT_TO_REF="$1" PRE_COMMIT_REMOTE_BRANCH="$2" bash -c "$GATE" 2>&1)" || GATE_RC=$?; }
gate_refuses() { if [ "$GATE_RC" -ne 0 ]; then ok "$1"; else bad "$1 — rc 0: $GATE_OUT"; fi; }
ORPH4="$(orphan four)"
gate "$ORPH4" refs/heads/graph-data
check_eq "a parentless tip bound for graph-data passes" 0 "$GATE_RC"
gate "$ORPH4" refs/heads/feat/orphan
gate_refuses "a parentless tip bound for another ref is refused"
CHILD="$(gitq -C "$WT" commit-tree "$ORPH4^{tree}" -p "$ORPH4" -m child)"
gate "${CHILD:?}" refs/heads/graph-data
gate_refuses "unrelated history with a parent is refused for graph-data"
gd="$(git -C "$WT" rev-parse --path-format=absolute --git-common-dir)" && [ -n "$gd" ] || exit 1
SHALLOW="$gd/shallow"
printf '%s\n' "$CHILD" > "$SHALLOW"
check_eq "the shallow boundary is in place" true "$(git -C "$WT" rev-parse --is-shallow-repository)"
gate "$CHILD" refs/heads/graph-data
rm -f "$SHALLOW"
gate_refuses "a shallow boundary does not make a commit with a parent parentless"
mkdir -p "$WT.nogrep" && printf '#!/bin/sh\nexit 2\n' > "$WT.nogrep/grep" && chmod +x "$WT.nogrep/grep"
check_eq "the failing grep stub is first on PATH" "$WT.nogrep/grep" "$(PATH="$WT.nogrep:$PATH" bash -c 'command -v grep')"
PATH="$WT.nogrep:$PATH" gate "$CHILD" refs/heads/graph-data
rm -rf "$WT.nogrep"
gate_refuses "a parent check that cannot run does not count as parentless"
git -C "$WT" replace "$CHILD" "$ORPH4"
check_lacks "the replacement hides the parent" "parent " "$(git -C "$WT" cat-file commit "$CHILD")"
gate "$CHILD" refs/heads/graph-data
git -C "$WT" replace -d "$CHILD" >/dev/null
gate_refuses "a replacement object does not make a tip parentless"
MAIN_SHA="$(git -C "$WT" rev-parse refs/remotes/origin/main)"
BEYOND="$(gitq -C "$WT" commit-tree "$MAIN_SHA^{tree}" -p "$MAIN_SHA" -m beyond)"
git -C "$WT" update-ref refs/remotes/origin/main "${BEYOND:?}"
git -C "$WT" replace "$BEYOND" "$ORPH4"
MB_RC=0; git -C "$WT" merge-base origin/main "$SEED_SHA" >/dev/null 2>&1 || MB_RC=$?
check_eq "the replacement hides the shared root" 1 "$MB_RC"
gate "$SEED_SHA" refs/heads/graph-data
git -C "$WT" replace -d "$BEYOND" >/dev/null
gate_refuses "a replacement object does not make shared history unrelated"
printf '%s\n' "$BEYOND" > "$SHALLOW"
MB_RC=0; git -C "$WT" merge-base origin/main "$SEED_SHA" >/dev/null 2>&1 || MB_RC=$?
check_eq "the shallow boundary hides the shared root" 1 "$MB_RC"
gate "$SEED_SHA" refs/heads/graph-data
rm -f "$SHALLOW"
git -C "$WT" update-ref refs/remotes/origin/main "$MAIN_SHA"
gate_refuses "a shallow repository does not make shared history unrelated"
gate 0000000000000000000000000000000000000001 refs/heads/graph-data
gate_refuses "a tip that is not a commit is refused"
WORK_TIP="$(git -C "$WT" rev-parse HEAD)"
gate "$WORK_TIP" refs/heads/graph-data
check_eq "a clean branch passes" 0 "$GATE_RC"
violation() {
    mkdir -p "$(dirname "$WT/$2")"
    printf '%s\n' "$3" > "$WT/$2"
    gitq -C "$WT" add -A
    gitq -C "$WT" commit --quiet --no-verify -m "test: violation"
    for ref in refs/heads/feat/work refs/heads/graph-data; do
        gate "$(git -C "$WT" rev-parse HEAD)" "$ref"
        gate_refuses "$1 is refused for $ref"
        check_has "$1 is named by its lint for $ref" "$4" "$GATE_OUT"
    done
    gitq -C "$WT" reset --quiet --hard "$WORK_TIP"
}
violation "a ceiling marker" note.txt "$(printf 'pony%s: x' tail)" "note.txt:1:"
violation "a ticket key in a test file" scripts/test-key.sh "key=$(printf 'HIM%s-1' MEL)" "ticket id"
violation "a new code comment" scripts/remark.sh "$(printf 'x=1\n%s plain remark' '#')" "check-new-comments"

echo "a refusal from the chain is named once, with no guessed cause"
printf '{"nodes":[],"edges":[],"built_at_commit":"%s","rev":4}\n' "$SEED_SHA" > "$SRC/graph.json"
: > "$TMP/alerts.log"
printf '#!/usr/bin/env bash\necho "ERROR: remote policy says no (marker-9437)" >&2\nexit 1\n' > "$SHIM"
run_publish
check_eq "a refused push exits 5" 5 "$PUB_RC"
check_has "the output names the hook's reason" "marker-9437" "$PUB_OUT"
check_eq "the alert names it exactly once" 1 "$(count_in 'marker-9437' "$(alerts)")"
check_lacks "the alert claims no cause it does not know" "the tip moved" "$(alerts)"

echo "a code-review notice that is not a refusal is not named as the reason"
: > "$TMP/alerts.log"
printf '#!/usr/bin/env bash\necho "→ code-review: WARNING feat/work is 3 commits behind origin/main — to catch up: git merge origin/main" >&2\necho "ERROR: remote policy says no (marker-9437b)" >&2\nexit 1\n' > "$SHIM"
run_publish
check_eq "a refused push exits 5" 5 "$PUB_RC"
check_has "the alert names the refusing line" "marker-9437b" "$(alerts)"
check_lacks "the alert does not name the warning" "commits behind" "$(alerts)"
: > "$TMP/alerts.log"
printf '#!/usr/bin/env bash\necho "→ code-review: SKIP_CR=1 set — skipping marker write (WARNING: review locally)" >&2\necho "→ code-review: pushed destination x has no matching local branch — refusing the push (marker-9437c)" >&2\nexit 1\n' > "$SHIM"
run_publish
check_eq "a push refused by the code-review gate exits 5" 5 "$PUB_RC"
check_has "the alert names the code-review refusal" "marker-9437c" "$(alerts)"
check_lacks "the alert does not name the skip notice" "skipping marker write" "$(alerts)"

echo "an unrecognised refusal gets a neutral reason"
: > "$TMP/alerts.log"
printf '#!/usr/bin/env bash\necho "something unrecognisable on stderr" >&2\nexit 1\n' > "$SHIM"
run_publish
check_eq "a refused push exits 5" 5 "$PUB_RC"
check_has "the alert says no refusal line was recognised" "no refusal line recognised" "$(alerts)"
check_lacks "the alert claims no cause" "the tip moved" "$(alerts)"
check_lacks "the alert does not repeat the unrecognised text" "unrecognisable" "$(alerts)"

echo "member names leave the published report, and the real scan still refuses a key elsewhere"
cp "$TMP/shim.saved" "$SHIM"
if [ -n "$REAL_GITLEAKS" ]; then
    VALUE="$(python3 -c 'import base64,hashlib; print(base64.b32encode(hashlib.sha256(b"neighbour").digest()).decode()[:24])')"
    printf '# GRAPH_REPORT\n### Community 0 - "x"\nNodes (2): judge_token_name, %s\n' "$VALUE" > "$SRC/GRAPH_REPORT.md"
    cp "$SRC/GRAPH_REPORT.md" "$TMP/report.before"
    mkdir "$TMP/unfiltered" && cp "$TMP/report.before" "$TMP/unfiltered/GRAPH_REPORT.md"
    scan_rc=0
    "$REAL_GITLEAKS" detect --no-git --no-banner --redact --log-level error -f json -r "$TMP/unfiltered.json" --config "$REPO_ROOT/.gitleaks.toml" --source "$TMP/unfiltered" >/dev/null 2>&1 || scan_rc=$?
    check_eq "the scan still flags the names in the unfiltered report" 1 "$scan_rc"
    check_eq "the scan names the report, the rule and the member row" "GRAPH_REPORT.md generic-api-key 3" \
        "$(python3 -c 'import json,os,sys
for x in json.load(open(sys.argv[1])): print(os.path.basename(x["File"]), x["RuleID"], x["StartLine"])' "$TMP/unfiltered.json" 2>&1)"
    GRAPH_CHANNEL_GITLEAKS="$REAL_GITLEAKS" run_publish
    check_eq "two neighbouring names that read as a key publish rc 0" 0 "$PUB_RC"
    check_eq "the published report keeps the member count and no name" $'# GRAPH_REPORT\n### Community 0 - "x"\nNodes (2):' "$(git -C "$BARE" cat-file blob refs/heads/graph-data:GRAPH_REPORT.md)"
    if cmp -s "$SRC/GRAPH_REPORT.md" "$TMP/report.before"; then ok "the source report is left as it was"; else bad "the publisher rewrote the source report"; fi
    KEY_TIP="$(tip)"
    printf 'api_key = "%s"\n' "$VALUE" >> "$SRC/GRAPH_REPORT.md"
    GRAPH_CHANNEL_GITLEAKS="$REAL_GITLEAKS" run_publish
    check_eq "a made-up key outside a member row is refused rc 3" 3 "$PUB_RC"
    check_has "the refusal names the report and the rule" "file=GRAPH_REPORT.md rule=generic-api-key" "$PUB_OUT"
    check_eq "a refused report leaves the published one" "$KEY_TIP" "$(tip)"
elif [ -n "${CI:-}" ] && [ "$(uname -s)" = Linux ]; then
    bad "gitleaks is not on PATH, and every Linux CI shard installs it"
else
    echo "  SKIP: gitleaks not installed, the member-row rows did not run"
fi

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
