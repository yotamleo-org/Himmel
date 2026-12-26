#!/usr/bin/env bash
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK CR_REQUIRE_CROSS_MODEL
export FORCE_COLOR=3
export HIMMEL_POLICY_FOLLOWS_HOME=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="$SCRIPT_DIR/../lib"
# shellcheck source=../lib/timeout-bin.sh
. "$LIB_DIR/timeout-bin.sh"
# shellcheck source=../lib/fixture-tempdir.sh
. "$LIB_DIR/fixture-tempdir.sh"

PASS=0
FAIL=0
LAST_CLEAR_OUT=""
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

REPO_TEMPLATE=""
FLOOR_KEYS=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the key dir failed" >&2; exit 1; }
trap '[ -n "$REPO_TEMPLATE" ] && rm -rf "$REPO_TEMPLATE"; rm -rf "$FLOOR_KEYS"' EXIT
export CR_FLOOR_KEY_DIR="$FLOOR_KEYS/keys"
printf '{"allowFrom":["12345"]}\n' > "$FLOOR_KEYS/access.json"
export TELEGRAM_ACCESS_PATH="$FLOOR_KEYS/access.json"
export MERGE_BLOCK_ALERT_CMD=true

build_repo_template() {
    REPO_TEMPLATE=$(fixture_mktemp_dir) || return 1
    (
        fixture_enter_git_init_dir "$REPO_TEMPLATE" || exit 1
        git init -q -b main .
        git config user.email t@t.t; git config user.name t
        echo hi > f.txt
        git add f.txt
        git commit -qm "base"
        git checkout -qb feat/x
        echo more >> f.txt
        echo ':' > g.sh
        git add g.sh
        git commit -qam "work"
        git init -q --bare .git/test-origin.git
        git remote add origin .git/test-origin.git
        git push -q -u origin feat/x
    ) >/dev/null 2>&1 || { rm -rf "$REPO_TEMPLATE"; return 1; }
    mkdir -p "$REPO_TEMPLATE/scripts/cr" "$REPO_TEMPLATE/scripts/lib" "$REPO_TEMPLATE/scripts/lint" "$REPO_TEMPLATE/bin" \
        || { rm -rf "$REPO_TEMPLATE"; return 1; }
    local f
    for f in clear-review-marker.sh ledger-append.sh blast-scope.cjs anchor-handoff.sh set-impl-family.sh review-round.sh ledger-amend-auth.js claude-floor.mjs; do
        cp "$SCRIPT_DIR/$f" "$REPO_TEMPLATE/scripts/cr/$f" \
            || { echo "FAIL: cp $f into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    done
    for f in station-id.cjs policy-home.cjs chokepoint-seam-guard.sh shared-branch-lock.sh review-default-base.sh timeout-bin.sh merge-block-alert.sh; do
        cp "$LIB_DIR/$f" "$REPO_TEMPLATE/scripts/lib/$f" \
            || { echo "FAIL: cp $f into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    done
    cp "$SCRIPT_DIR/../lint/check-history-comments.sh" "$SCRIPT_DIR/../lint/ticket-refs.awk" "$SCRIPT_DIR/../lint/ticket-ref-allow.tsv" "$REPO_TEMPLATE/scripts/lint/" \
        || { echo "FAIL: cp history-comments gate files into template failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
    git -C "$REPO_TEMPLATE" add -A scripts/cr scripts/lib scripts/lint bin \
        || { echo "FAIL: git add of template scaffold failed" >&2; rm -rf "$REPO_TEMPLATE"; return 1; }
}

make_repo() {
    tmp=$(fixture_mktemp_dir) || return 1
    cp -r "$REPO_TEMPLATE"/. "$tmp"/ || { rm -rf "$tmp"; return 1; }
}

write_marker() {
    local tmp="$1" sha="$2" base ts="2026-12-01T10:00:00+00:00"
    base=$(git -C "$tmp" rev-parse --verify refs/heads/main)
    mkdir -p "$tmp/.git/cr-pending/feat"
    printf '%s | %s | full | origin | refs/heads/feat/x | .git/test-origin.git | %s\n' "$ts" "$sha" "$base" > "$tmp/.git/cr-pending/feat/x"
}

write_ledger() {
    local tmp="$1" l; shift
    : > "$tmp/.git/cr-critic-scores.jsonl"
    for l in "$@"; do printf '%s\n' "$l" >> "$tmp/.git/cr-critic-scores.jsonl"; done
}

avail_ok() { printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}' "$1"; }
tip_row() { printf '{"kind":"%s","ts":"2026-12-01T10:30:00Z","branch":"feat/x","head":"%s","status":"ok"}' "$1" "$2"; }

stub_gh() {
    printf "#!/usr/bin/env bash\nfor a in \"\$@\"; do [ \"\$a\" = \"--head\" ] && exit 0; done\nexit 1\n" > "$1/bin/gh"
    chmod +x "$1/bin/gh"
}
stub_check_ci() {
    printf '#!/usr/bin/env bash\nexit 0\n' > "$1/scripts/check-ci.sh"
    chmod +x "$1/scripts/check-ci.sh"
}

stub_gh_pr() {
    printf "#!/usr/bin/env bash\nfor a in \"\$@\"; do [ \"\$a\" = \"--head\" ] && { echo \"7 %s\"; exit 0; }; done\nexit 1\n" "$2" > "$1/bin/gh"
    chmod +x "$1/bin/gh"
}
stub_check_ci_read_only() {
    printf '#!/usr/bin/env bash\ngrep -qF "trivial-descendant of reviewed head" .git/cr-critic-scores.jsonl\n[ $? -eq 1 ]\n' > "$1/scripts/check-ci.sh"
    chmod +x "$1/scripts/check-ci.sh"
}
ledger_sha() { sha256sum < "$1/.git/cr-critic-scores.jsonl" | cut -d' ' -f1; }
carry_rows_at() { { grep -F "\"head\":\"$2\"" "$1/.git/cr-critic-scores.jsonl" 2>/dev/null || true; } | grep -cF "trivial-descendant of reviewed head" || true; }

run_clear() {
    local tmp="$1" expected="$2" name="$3"; shift 3
    local rc=0 out
    out=$(cd "$tmp" && env HIMMEL_REPO="$tmp" PATH="$tmp/bin:$PATH" bash "$tmp/scripts/cr/clear-review-marker.sh" "$@" 2>&1) || rc=$?
    LAST_CLEAR_OUT="$out"
    if [ "$rc" -eq "$expected" ]; then pass; else
        fail "$name (expected rc=$expected, got $rc)"; echo "    out: $out" >&2
    fi
}

merge_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    printf 'l1\nl2\nl3\nl4\nl5\n' > "$tmp/c.txt"
    git -C "$tmp" add c.txt && git -C "$tmp" commit -qm "scaffold c" -- c.txt
    git -C "$tmp" branch -f main feat/x
    sed 's/^l2$/L2/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt"
    git -C "$tmp" commit -qam "A: reviewed head"
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    git -C "$tmp" checkout -q main
    sed 's/^l4$/L4/' "$tmp/c.txt" > "$tmp/c.new" && mv "$tmp/c.new" "$tmp/c.txt" && git -C "$tmp" commit -qam "main: next to the PR hunk"
    git -C "$tmp" update-ref refs/remotes/origin/main refs/heads/main
    git -C "$tmp" checkout -q feat/x
    git -C "$tmp" merge -q --no-ff --no-edit main >/dev/null 2>&1 || fail "merge_case: merge-forward"
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp"; stub_check_ci "$tmp"
}

carried() { case "$LAST_CLEAR_OUT" in *"via=clean-merge-forward"*) return 0 ;; esac; return 1; }

build_repo_template || { echo "FAIL: could not build repo template fixture" >&2; exit 1; }

echo "== clear-review-marker.sh tip-row tests =="

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")"
run_clear "$tmp" 0 "1 a clean merge of main with no row at the tip clears -> exit 0"
if carried; then pass; else fail "1: the carry must audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")"
mv "$tmp/scripts/cr/ledger-append.sh" "$tmp/scripts/cr/ledger-append.saved"
printf 'exit 1\n' > "$tmp/scripts/cr/ledger-append.sh"
run_clear "$tmp" 14 "carry append failure refuses the clear"
if [ -f "$tmp/.git/cr-pending/feat/x" ] && [ "$(carry_rows_at "$tmp" "$B")" = 0 ]; then pass; else fail "failed append lost the hold"; fi
mv "$tmp/scripts/cr/ledger-append.saved" "$tmp/scripts/cr/ledger-append.sh"
run_clear "$tmp" 0 "retry after the writer is repaired"
if [ ! -e "$tmp/.git/cr-pending/feat/x" ] && [ "$(carry_rows_at "$tmp" "$B")" = 1 ]; then pass; else fail "retry did not publish exactly one carry row"; fi
rm -rf "$tmp"

for _kind in evidence impacted round-scope security-audit; do
    merge_case
    write_ledger "$tmp" "$(avail_ok "$sha")" "$(tip_row "$_kind" "$B")"
    run_clear "$tmp" 0 "2 a $_kind row at the tip still clears through the clean merge -> exit 0"
    if carried; then pass; else fail "2: a $_kind row at the tip must still audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
    rm -rf "$tmp"
done

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(avail_ok "$B")"
run_clear "$tmp" 0 "3 an avail review row at the tip clears on its own evidence -> exit 0"
if carried; then fail "3: a review row at the tip must not take the clean-merge-forward carry (got: $LAST_CLEAR_OUT)"; else pass; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"sug","file":"c.txt","line":1,"verdict":"agreed"}' "$B")"
run_clear "$tmp" 14 "3b a finding row at the tip with no avail row of its own refuses -> exit 14"
if carried; then fail "3b: a finding row at the tip must not take the clean-merge-forward carry"; else pass; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh_pr "$tmp" "$B"; stub_check_ci_read_only "$tmp"
run_clear "$tmp" 0 "4 an open PR's clean merge-forward clears in one run, no carry row when check-ci reads -> exit 0"
if carried; then pass; else fail "4: the carry must audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
if [ "$(carry_rows_at "$tmp" "$B")" = 1 ]; then pass; else fail "4: exactly one carry row at the tip expected"; fi
if [ ! -e "$tmp/.git/cr-pending/feat/x" ]; then pass; else fail "4: the marker must be cleared"; fi
rm -rf "$tmp"

merge_case
prior=$(git -C "$tmp" rev-parse --verify "$sha^")
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"finding","head":"%s","branch":"feat/x","model":"codex","finding_id":"r1","severity":"imp","file":"c.txt","line":1,"verdict":"agreed","fingerprint":"fp-r1"}' "$prior")"
mkdir -p "$tmp/.git/cr-class-sweeps/feat"
printf 'SWEEP [r1@%s] class=typo :: sites=c.txt:1, f.txt:1\n' "$prior" > "$tmp/.git/cr-class-sweeps/feat/x"
stub_gh_pr "$tmp" "$B"
printf '#!/usr/bin/env bash\ngrep -qF "Promoted from agreed" .git/cr-critic-scores.jsonl\n[ $? -eq 1 ]\n' > "$tmp/scripts/check-ci.sh"
run_clear "$tmp" 0 "4p at a merge-forward tip no promotion is written when check-ci reads -> exit 0"
if grep -qF "Promoted from agreed" "$tmp/.git/cr-critic-scores.jsonl"; then pass; else fail "4p: the green run must write the promotion"; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh_pr "$tmp" "$B"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/scripts/check-ci.sh"
before=$(ledger_sha "$tmp")
run_clear "$tmp" 16 "5a a red check-ci refuses -> exit 16"
if [ -n "$before" ] && [ "$(ledger_sha "$tmp")" = "$before" ]; then pass; else fail "5a: a refused merge-forward clear must leave the ledger byte-identical"; fi
if [ -f "$tmp/.git/cr-pending/feat/x" ]; then pass; else fail "5a: the marker must stay"; fi
stub_check_ci_read_only "$tmp"
run_clear "$tmp" 0 "5b the rerun on green CI clears -> exit 0"
if carried; then pass; else fail "5b: the rerun must take the clean-merge-forward carry (got: $LAST_CLEAR_OUT)"; fi
if [ "$(carry_rows_at "$tmp" "$B")" = 1 ]; then pass; else fail "5b: the green run must write exactly one carry row"; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(printf '{"kind":"avail","head":"%s","model":"claude","status":"ok","detail":"trivial-descendant of reviewed head %s (carried by clear-cr-marker)"}' "$B" "$sha")"
rm -f "$tmp/.git/cr-review-rounds/feat/x.head"
run_clear "$tmp" 14 "5c a leftover carry row with no reviewed head on record is not the tip's own review -> exit 14"
case "$LAST_CLEAR_OUT" in *"no critic responded"*) pass ;; *) fail "5c: must refuse for no responders (got: $LAST_CLEAR_OUT)" ;; esac
rm -rf "$tmp"

merge_case
echo 'echo extra' >> "$tmp/g.sh"
git -C "$tmp" commit -qam "extra work after the merge"
git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$B"
write_ledger "$tmp" "$(avail_ok "$sha")"
stub_gh_pr "$tmp" "$B"; stub_check_ci_read_only "$tmp"
run_clear "$tmp" 14 "6 a merge-forward plus its own code change still needs its own review -> exit 14"
if [ "$(carry_rows_at "$tmp" "$B")" = 0 ]; then pass; else fail "6: a refused non-carry clear must leave no carry row"; fi
rm -rf "$tmp"

delegation_row() { printf '{"kind":"delegation","ts":"2026-12-01T10:30:00Z","branch":"feat/x","head":"%s","reason":"diff touches scripts/cr/ - branch self-review required","detail":"anchor=/a delegate=/b"}' "$1"; }

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")"
stub_gh_pr "$tmp" "$B"; stub_check_ci_read_only "$tmp"
run_clear "$tmp" 0 "7 an open PR's clean merge-forward tip with only a delegation row clears in one run -> exit 0"
if carried; then pass; else fail "7: a delegation row at the tip must still audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
if [ "$(carry_rows_at "$tmp" "$B")" = 1 ]; then pass; else fail "7: exactly one carry row at the tip expected"; fi
if [ ! -e "$tmp/.git/cr-pending/feat/x" ]; then pass; else fail "7: the marker must be cleared"; fi
rm -rf "$tmp"

for _kind in delegation preflight blast comments; do
    merge_case
    write_ledger "$tmp" "$(avail_ok "$sha")" "$(tip_row "$_kind" "$B")"
    run_clear "$tmp" 0 "7a a $_kind row at the tip still clears through the clean merge -> exit 0"
    if carried; then pass; else fail "7a: a $_kind row at the tip must still audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
    rm -rf "$tmp"
done

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")" "$(printf '{"kind":"blast","ts":"2026-12-01T10:31:00Z","branch":"feat/x","head":"%s","status":"ran","duration_secs":120}' "$B")" "$(tip_row impacted "$B")"
stub_gh_pr "$tmp" "$B"; stub_check_ci_read_only "$tmp"
run_clear "$tmp" 0 "7e the PR 5885 54796482 shape (delegation, blast, impacted at an open PR's clean merge-forward tip) clears in one run -> exit 0"
if carried; then pass; else fail "7e: must audit via=clean-merge-forward (got: $LAST_CLEAR_OUT)"; fi
if [ "$(carry_rows_at "$tmp" "$B")" = 1 ]; then pass; else fail "7e: exactly one carry row at the tip expected"; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")" "$(avail_ok "$B")"
run_clear "$tmp" 0 "7b a delegation row plus an avail review row at the tip clears on the tip's own evidence -> exit 0"
if carried; then fail "7b: a tip with its own review row must not take the clean-merge-forward carry (got: $LAST_CLEAR_OUT)"; else pass; fi
rm -rf "$tmp"

merge_case
write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"sug","file":"c.txt","line":1,"verdict":"agreed"}' "$B")"
run_clear "$tmp" 14 "7c a delegation row plus a finding row at the tip with no avail row refuses -> exit 14"
if carried; then fail "7c: a finding row at the tip must not take the clean-merge-forward carry"; else pass; fi
rm -rf "$tmp"

for _kind in score amend ci-red-unlock disposition dependabot-go zz-unknown; do
    merge_case
    if [ "$_kind" = amend ]; then
        _row=$(printf '{"kind":"amend","ts":"2026-12-01T10:32:00Z","branch":"feat/x","target_head":"%s","finding_id":"codex-1","set":{"verdict":"fixed"}}' "$B")
    else
        _row=$(tip_row "$_kind" "$B")
    fi
    write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")" "$_row"
    run_clear "$tmp" 14 "7f a delegation row plus a $_kind row at the tip with no avail row refuses -> exit 14"
    if carried; then fail "7f: a $_kind row at the tip must not take the clean-merge-forward carry"; else pass; fi
    rm -rf "$tmp"
done

tests_only_case() {
    make_repo || exit 1
    git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1
    git -C "$tmp" branch -f main feat/x
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    printf ':\n' > "$tmp/scripts/cr/test-extra.sh"
    git -C "$tmp" add scripts/cr/test-extra.sh && git -C "$tmp" commit -qm "tests only" -- scripts/cr/test-extra.sh
    git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    stub_gh "$tmp"; stub_check_ci "$tmp"
}
tests_carried() { case "$LAST_CLEAR_OUT" in *"TRIVIAL-DESCENDANT branch="*) return 0 ;; esac; return 1; }

tests_only_case
write_ledger "$tmp" "$(avail_ok "$sha")"
run_clear "$tmp" 14 "7g a tests-only tip with no row of its own needs its own review -> exit 14"
if tests_carried; then fail "7g: a tests-only tip takes no carry (got: $LAST_CLEAR_OUT)"; else pass; fi
if [ "$(carry_rows_at "$tmp" "$B")" = 0 ]; then pass; else fail "7g: a refused clear must leave no carry row"; fi
rm -rf "$tmp"

for _kind in delegation preflight blast comments; do
    tests_only_case
    write_ledger "$tmp" "$(avail_ok "$sha")" "$(tip_row "$_kind" "$B")"
    run_clear "$tmp" 14 "7h a tests-only tip with a $_kind row still needs its own review -> exit 14"
    if tests_carried; then fail "7h: a $_kind row must keep the tests-only carry off (got: $LAST_CLEAR_OUT)"; else pass; fi
    rm -rf "$tmp"
done

merge_case
echo 'echo extra' >> "$tmp/g.sh"
git -C "$tmp" commit -qam "extra work after the merge"
git -C "$tmp" push -q origin feat/x >/dev/null 2>&1
B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
write_marker "$tmp" "$B"
write_ledger "$tmp" "$(avail_ok "$sha")" "$(delegation_row "$B")"
stub_gh_pr "$tmp" "$B"; stub_check_ci_read_only "$tmp"
run_clear "$tmp" 14 "7d a delegation row on a merge-forward with its own code change still needs its own review -> exit 14"
if [ "$(carry_rows_at "$tmp" "$B")" = 0 ]; then pass; else fail "7d: a refused non-carry clear must leave no carry row"; fi
rm -rf "$tmp"

jg_home=$(fixture_mktemp_dir) || { echo "FAIL: mktemp for the judge-go home failed" >&2; exit 1; }
trap '[ -n "$REPO_TEMPLATE" ] && rm -rf "$REPO_TEMPLATE"; rm -rf "$FLOOR_KEYS" "$jg_home"' EXIT
mkdir -p "$jg_home/home/.config/himmel" "$jg_home/root" "$jg_home/tmp"
printf '%064d\n' 7 > "$jg_home/home/.config/himmel/go-hmac.key"
chmod 600 "$jg_home/home/.config/himmel/go-hmac.key"

jg_env() {
    env HOME="$jg_home/home" HANDOVER_DIR="$jg_home/root" USER_SLUG=tuser HIMMEL_REPO="$tmp" \
        TMPDIR="${JG_TMPDIR:-$jg_home/tmp}" PATH="$tmp/bin:$PATH" \
        JG_PRS="$JG_PRS" JG_PR_RC="$JG_PR_RC" JG_THREADS="$JG_THREADS" "$@"
}

stub_gh_jg() {
    cat > "$1/bin/gh" <<'STUB'
#!/usr/bin/env bash
json="" q="" prev=""
for a in "$@"; do
    case "$prev" in
        --json) json="$a" ;;
        -q|--jq) q="$a" ;;
    esac
    prev="$a"
done
case "$1 $2" in
    "pr list")
        [ "$json" = number ] || exit 0
        [ "$JG_PR_RC" = 0 ] || exit "$JG_PR_RC"
        printf '%s' "$JG_PRS" | jq -r "$q" ;;
    "api graphql") printf '%s' "$JG_THREADS" | jq -r "$q" ;;
    *) exit 1 ;;
esac
STUB
    chmod +x "$1/bin/gh"
}

jg_threads() { printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[%s]}}}}}' "${1:-}"; }
jg_thread() { printf '{"isResolved":%s,"path":"%s","line":3,"originalLine":3,"comments":{"nodes":[{"author":{"login":"coderabbitai"},"createdAt":"2026-11-29T04:19:29Z"}]}}' "$1" "$2"; }

jg_record() {
    local qid="$1" scope body mac
    # shellcheck disable=SC2016  # $1 expands in the child shell
    scope=$(jg_env bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_scope "$1"' _ "$tmp") || { fail "jg_record: scope"; return 1; }
    jg_bucket="$jg_home/root/$scope/verdicts"
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    body=$(printf '# VERDICT %s - judge\n\nwriter-session: judge-sess-1\nwritten-at: 2026-11-29T04:18:42Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 1\n' "$qid" "$B"; printf x)
    body="${body%x}"
    # shellcheck disable=SC2016  # $1 to $3 expand in the child shell
    mac=$(printf '%s' "$body" | jg_env bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_mac "$2" "$3" judge' _ "$tmp" "$scope" "$qid") || { fail "jg_record: mac"; return 1; }
    mkdir -p "$jg_bucket/$qid"
    { printf '%s' "$body"; printf 'mac: %s\n' "$mac"; } > "$jg_bucket/$qid/judge.md"
}

jg_case() {
    local f
    make_repo || exit 1
    for f in station-id.cjs policy-home.cjs go-gate.sh handover-path.sh user-slug.sh forge.sh forge-github.sh forge-bitbucket.sh git-clean.sh gate-repo-resolver.sh load-dotenv.sh open-review-threads.sh; do
        cp "$LIB_DIR/$f" "$tmp/scripts/lib/$f" || { echo "FAIL: cp $f into the judge-go case failed" >&2; exit 1; }
    done
    git -C "$tmp" add scripts/lib
    { git -C "$tmp" commit -qm "scaffold" >/dev/null 2>&1 && git -C "$tmp" branch -f main feat/x; } \
        || { echo "FAIL: judge-go case scaffold commit or main move failed" >&2; exit 1; }
    sha=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    echo 'echo added' >> "$tmp/g.sh"
    { git -C "$tmp" commit -qam "non-test work past the reviewed head" && git -C "$tmp" push -q origin feat/x >/dev/null 2>&1; } \
        || { echo "FAIL: judge-go case work commit or push failed" >&2; exit 1; }
    B=$(git -C "$tmp" rev-parse --verify refs/heads/feat/x)
    write_marker "$tmp" "$B"
    write_ledger "$tmp" "$(printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok"}' "$sha")"
    mkdir -p "$tmp/.git/cr-review-rounds/feat"
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head"
    printf '3\n' > "$tmp/.git/cr-review-rounds/feat/x.round"
    rm -rf "$jg_home/root" "$jg_home/tmp"
    mkdir -p "$jg_home/root" "$jg_home/tmp"
    JG_PRS='[{"number":1}]' JG_PR_RC=0 JG_TMPDIR=""
    JG_THREADS=$(jg_threads)
    stub_gh_jg "$tmp"; stub_check_ci "$tmp"
    jg_record j8
}

jg_open_thread() { JG_THREADS=$(jg_threads "$(jg_thread false "${1:-f.txt}")"); }

jg_hand() {
    jg_rc=0
    jg_out=$(cd "$tmp" && jg_env bash "$tmp/scripts/cr/review-round.sh" judge-go --branch feat/x --head "$B" "$@" 2>"$jg_home/hand.err") || jg_rc=$?
}

jg_clear() {
    local expected="$1" name="$2" rc=0; shift 2
    LAST_CLEAR_OUT=$(cd "$tmp" && jg_env bash "$tmp/scripts/cr/clear-review-marker.sh" "$@" 2>&1) || rc=$?
    if [ "$rc" -eq "$expected" ]; then pass; else
        fail "$name (expected rc=$expected, got $rc)"; echo "    out: $LAST_CLEAR_OUT" >&2
    fi
}

jg_log() { cat "$tmp/.git/clear-cr-marker.log" 2>/dev/null; }
jg_refused_audit() { jg_log | grep -F ' JUDGE-GO-NOT-TAKEN '; }
jg_audit_has() {
    case "$(jg_refused_audit)" in
        *"$2"*) pass ;;
        *) fail "$1 (audit lines: $(jg_refused_audit))" ;;
    esac
}
jg_out_has() {
    case "$LAST_CLEAR_OUT" in
        *"$2"*) pass ;;
        *) fail "$1 (got: $LAST_CLEAR_OUT)" ;;
    esac
}

jg_stub_mktemp() {
    local real; real=$(command -v mktemp)
    rm -f "$jg_home/mktemp.log"
    # shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
    {
        echo '#!/usr/bin/env bash'
        printf 'real=%q\nmode=%s\nlog=%q\n' "$real" "$1" "$jg_home/mktemp.log"
        echo 'case " $* " in *" -t clear-cr-marker-jg.XXXXXX "*)'
        echo '    [ "$mode" = fail ] && { echo "mktemp: forced failure" >&2; exit 1; }'
        echo '    case "$TMPDIR" in /*) d=$TMPDIR ;; *) d=./$TMPDIR ;; esac'
        echo '    f=$("$real" "$d/clear-cr-marker-jg.XXXXXX") || exit $?'
        echo '    f=${f#./}'
        printf '%s\n' '    printf "%s\n" "$f" >> "$log"; printf "%s\n" "$f"; exit 0 ;;'
        echo 'esac'
        echo 'exec "$real" "$@"'
    } > "$tmp/bin/mktemp"
    chmod +x "$tmp/bin/mktemp"
}
jg_capture_in() {
    local got; got=$(sed -n 1p "$jg_home/mktemp.log" 2>/dev/null)
    case "$got" in
        "$2"/clear-cr-marker-jg.*) pass ;;
        *) fail "$1 (capture landed at: ${got:-nowhere})" ;;
    esac
}
jg_dir_empty() {
    local listing
    if ! listing=$(ls -A "$2" 2>/dev/null); then fail "$1 (the folder could not be listed: $2)"
    elif [ -z "$listing" ]; then pass
    else fail "$1 (left: $listing)"; fi
}

jg_case
jg_hand
if [ "$jg_rc" -eq 0 ] && [ "$jg_out" = "j8/judge" ] && grep -qF "\"kind\":\"judge-go\"" "$tmp/.git/cr-critic-scores.jsonl"; then pass; else
    fail "8a the real verb accepts the signed GO by hand and records the judge-go row (rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"
fi

jg_open_thread
jg_stub_mktemp record
jg_clear 14 "8b a thread opened after the hand run accepted -> exit 14"
jg_out_has "8b stderr names the open thread count" "1 unresolved review thread(s)"
jg_out_has "8b stderr names the thread" "f.txt:3 by coderabbitai"
jg_audit_has "8b the audit line names the verb's refusal" "sha=$B rc=8 reason=review-round: 1 unresolved review thread(s)"
jg_capture_in "8b the capture landed in the fixture folder" "$jg_home/tmp"
jg_dir_empty "8b the clear must leave no temp file" "$jg_home/tmp"

JG_THREADS=$(jg_threads "$(jg_thread true f.txt)")
jg_clear 0 "8c the same GO clears once the thread is resolved -> exit 0"
jg_out_has "8c the accept line is unchanged" "JUDGE-GO branch=feat/x sha=$B reviewed_head=$sha source=judge:j8/judge"
rm -rf "$tmp"

jg_case
JG_PR_RC=1
jg_clear 14 "8d a failed PR lookup -> exit 14"
jg_audit_has "8d the audit reason is the refusal, not the warning" "reason=review-round: cannot resolve the one open PR"
rm -rf "$tmp"

jg_case
JG_PRS='[{"number":1},{"number":2}]'
jg_clear 14 "8e two open PRs -> exit 14"
jg_audit_has "8e the audit reason names the PR lookup" "reason=review-round: cannot resolve the one open PR"
rm -rf "$tmp"

jg_rebased_case() {
    local x
    jg_case
    x=$(git -C "$tmp" commit-tree "$sha^{tree}" -p "$sha" -m "rebased head") || { fail "C: commit-tree failed"; return 1; }
    printf '%s\n' "$sha" > "$tmp/.git/cr-review-rounds/feat/x.head.prev"
    printf '%s\n' "$x" > "$tmp/.git/cr-review-rounds/feat/x.head"
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"claude","status":"ok"}\n' "$x" >> "$tmp/.git/cr-critic-scores.jsonl"
}

jg_rebased_case
jg_clear 0 "C1 7835 rebased: --check-findings --assume-go with a non-ancestor recorded head keeps its base exit" --check-findings --tip "$B" --assume-go feat/x
rm -rf "$tmp"

jg_rebased_case
jg_clear 14 "C2 7835 rebased full clear: a non-ancestor recorded head fails closed" feat/x
jg_out_has "C2 the refusal is a promote error" "reason=promote-error"
jg_out_has "C2 the lead-in names an unclean round" "or an unclean round"
jg_out_has "C2 promote names the missing critic row" "no critic row at"
rm -rf "$tmp"

jg_case
mkdir -p "$jg_bucket/a0"; : > "$jg_bucket/a0/judge.md"
jg_clear 14 "8f an empty record in the bucket -> exit 14"
jg_audit_has "8f the audit reason names the unreadable record" "reason=review-round: a0/judge.md cannot be read whole"
rm -rf "$tmp"

jg_case
jg_open_thread
jg_clear 0 "8g --check-findings runs to its end" --check-findings --tip "$B" feat/x
case "$LAST_CLEAR_OUT" in *stand-in*) fail "8g --check-findings must print no stand-in line (got: $LAST_CLEAR_OUT)" ;; *) pass ;; esac
: > "$jg_home/sweeps"
jg_clear 0 "8g --check-sweeps runs to its end" --check-sweeps "$jg_home/sweeps" feat/x
case "$LAST_CLEAR_OUT" in *stand-in*) fail "8g --check-sweeps must print no stand-in line (got: $LAST_CLEAR_OUT)" ;; *) pass ;; esac
if [ -z "$(jg_refused_audit)" ]; then pass; else fail "8g a read mode must write no JUDGE-GO-NOT-TAKEN line"; fi
jg_stub_mktemp fail
jg_clear 0 "8g --check-sweeps with no temp dir runs to its end" --check-sweeps "$jg_home/sweeps" feat/x
case "$LAST_CLEAR_OUT" in *mktemp*) fail "8g a read mode must print no temp-file error (got: $LAST_CLEAR_OUT)" ;; *) pass ;; esac
rm -rf "$tmp"

jg_case
jg_open_thread 'x\nreview-round: forged reason\u001b[2J'
jg_clear 14 "8h a thread path from GitHub -> exit 14"
jg_audit_has "8h the audit reason is the verb's own line" "reason=review-round: 1 unresolved review thread(s)"
jg_forged=0
case "$(jg_log)" in *forged*) jg_forged=1 ;; esac
if [ "$(jg_refused_audit | wc -l)" -eq 1 ] && [ "$jg_forged" -eq 0 ]; then pass; else
    fail "8h exactly one not-taken line and no forged text in the audit log (log: $(jg_log))"
fi
jg_out_has "8h stderr holds the thread path with its bracket text" "forged reason[2J"
case "$LAST_CLEAR_OUT" in *$'\033'*) fail "8h stderr must hold no escape byte" ;; *) pass ;; esac
rm -rf "$tmp"

jg_case
jg_open_thread
printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok"}\n' "$B" >> "$tmp/.git/cr-critic-scores.jsonl"
jg_clear 0 "8i a tip with its own review still clears -> exit 0"
if [ "$(jg_log | grep -oE ' (JUDGE-GO-NOT-TAKEN|CLEARED) ' | tr -d ' ' | tr '\n' ' ')" = "JUDGE-GO-NOT-TAKEN CLEARED " ]; then pass; else
    fail "8i the not-taken line comes before CLEARED (log: $(jg_log))"
fi
jg_out_has "8i stderr says the stand-in was not taken" "was not taken, the gates run at the tip"
rm -rf "$tmp"

jg_case
rm -rf "$jg_bucket"
jg_clear 14 "8j no verdict folder -> exit 14"
jg_audit_has "8j the audit reason carries the verb's exit 1" "rc=1 reason=review-round: no signed judge GO at $B"
rm -rf "$tmp"

jg_case
jg_open_thread
jg_stub_mktemp fail
jg_clear 14 "8k no temp file to capture into -> exit 14"
jg_audit_has "8k the audit line says the reason was not captured" "rc=8 reason=not captured"
rm -rf "$tmp"

jg_case
jg_open_thread
mkdir "$tmp/-scratch"
JG_TMPDIR="-scratch"
jg_stub_mktemp record
jg_clear 14 "8n a temp dir whose name starts with a dash -> exit 14"
jg_audit_has "8n the audit line still names the verb's refusal" "rc=8 reason=review-round: 1 unresolved review thread(s)"
jg_capture_in "8n the capture landed in the dash-named folder" "-scratch"
jg_dir_empty "8n the clear must leave no temp file" "$tmp/-scratch"
rm -rf "$tmp"

jg_case
jg_open_thread
jg_hand --open-threads-ok "chief ruled it answered"
if [ "$jg_rc" -eq 0 ] && [ "$jg_out" = "j8/judge" ]; then pass; else fail "8m the hand run with the override accepts (rc=$jg_rc out=$jg_out)"; fi
jg_clear 14 "8m the clear passes no override -> exit 14"
case "$LAST_CLEAR_OUT" in
    *"the clear passes no --open-threads-ok"*"1 unresolved review thread(s)"*) pass ;;
    *) fail "8m stderr says the override does not reach the clear, then the verb's refusal (got: $LAST_CLEAR_OUT)" ;;
esac
rm -rf "$tmp"

jg_case
cat > "$tmp/scripts/cr/review-round.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = judge-go ] || exit 1
echo "  x:1 by a at t" >&2
exit 5
STUB
jg_clear 14 "8l a verb that prints no line of its own -> exit 14"
jg_audit_has "8l the audit reason is unparsed, never another line" "rc=5 reason=unparsed"
rm -rf "$tmp"

jg_scope() {
    # shellcheck disable=SC2016
    jg_env bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_scope "$1"' _ "$tmp"
}

jg_gov() {
    local qid="$1" name="$2" word="$3" head="$4" stamp="$5" scope body mac x
    shift 5
    scope=$(jg_scope) || { fail "jg_gov: scope"; return 1; }
    # shellcheck disable=SC2016
    body=$(printf '# VERDICT %s - %s\n\nwriter-session: judge-sess-1\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 1\n' "$qid" "$name" "$stamp" "$word" "$head"; printf x)
    body="${body%x}"
    for x in "$@"; do body="$body$x"$'\n'; done
    # shellcheck disable=SC2016
    mac=$(printf '%s' "$body" | jg_env bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_mac "$2" "$3" "$4"' _ "$tmp" "$scope" "$qid" "$name") || { fail "jg_gov: mac"; return 1; }
    mkdir -p "$jg_bucket/$qid"
    { printf '%s' "$body"; printf 'mac: %s\n' "$mac"; } > "$jg_bucket/$qid/$name.md"
}

jg_sha() {
    # shellcheck disable=SC2016
    jg_env bash -c '. "$1/scripts/lib/go-gate.sh" && go_record_sha256' _ "$tmp" < "$jg_bucket/$1/$2.md"
}

jg_go_sh_rc() {
    local scope
    scope=$(jg_scope) || return 2
    # shellcheck disable=SC2016
    jg_env bash -c '. "$1/scripts/lib/go-gate.sh"; s=$(go_supersede_of "$2/sup1" "$3" "$4") || exit 2; go_nogo_after "$2" 1 "$1" "$3" "$s" "$4" >/dev/null' _ "$tmp" "$jg_bucket" "$B" "$scope"
}

jg_sup_case() {
    jg_case
    jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:10:00Z ${1:+"nogo-cause: $1"} || return 1
    jg_nsha=$(jg_sha nogo1 judge)
    jg_gov sup1 judge GO "$B" 2026-11-29T04:20:00Z "supersedes: ${2:-nogo1/judge:$jg_nsha}"
}

jg_expect() {
    local want="$1" label="$2" gsrc=0
    jg_hand
    jg_go_sh_rc || gsrc=$?
    if [ "$jg_rc" -eq "$want" ]; then pass; else fail "$label: judge-go wants rc $want (rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"; fi
    if { [ "$want" -eq 0 ] && [ "$gsrc" -eq 0 ]; } || { [ "$want" -ne 0 ] && [ "$gsrc" -eq 1 ]; }; then pass; else fail "$label: go.sh's go_nogo_after answers rc $gsrc, judge-go rc $jg_rc"; fi
}

jg_case
rm -f "$jg_bucket/j8/judge.md"
jg_gov j9 "delta-noop-$B" GO "$B" 2026-11-29T04:10:00Z "delta: no-op" "delta-judged: $sha" "delta-class: none" "delta-main: $(git -C "$tmp" rev-parse main)"
jg_hand
if [ "$jg_rc" -ne 0 ] && grep -qF "j9/delta-noop-$B is a carry record, not a review" "$jg_home/hand.err"; then pass; else
    fail "13392 a signed carry record stands in for no critic (rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"
fi
jg_clear 14 "13392 the clear takes no carry record as the judge GO -> exit 14"
rm -rf "$tmp"

jg_case
rm -f "$jg_bucket/j8/judge.md"
jg_gov j9 "delta-noop-$B" GO "$B" 2026-11-29T04:10:00Z "delta: no-op" "delta-judged: $sha" "delta-class: none" "delta-main: $(git -C "$tmp" rev-parse main)" "" "$(printf '%0200000d' 0)"
jg_hand
if [ "$jg_rc" -ne 0 ] && grep -qF "j9/delta-noop-$B is a carry record, not a review" "$jg_home/hand.err"; then pass; else
    fail "13392 a carry record longer than a pipe holds is read the same (rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"
fi
rm -rf "$tmp"

jg_sup_case ci
jg_expect 0 "9a a ci NO-GO at the head superseded by a signed same-head GO"
if [ "$jg_out" = "sup1/judge" ]; then pass; else fail "9a the superseding GO is the one taken (out=$jg_out)"; fi
rm -rf "$tmp"

jg_sup_case outside-code
jg_expect 0 "9b an outside-code NO-GO at the head superseded by a signed same-head GO"
rm -rf "$tmp"

jg_case
jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:10:00Z "nogo-cause: ci"
jg_gov sup1 judge GO "$B" 2026-11-29T04:20:00Z
jg_expect 8 "9c an unnamed ci NO-GO at the head still refuses"
rm -rf "$tmp"

jg_sup_case ""
jg_expect 8 "9d a defect NO-GO named by the GO still refuses"
rm -rf "$tmp"

jg_sup_case authority
jg_expect 8 "9e an authority NO-GO with no held ruling still refuses"
rm -rf "$tmp"

jg_sup_case ci "nogo1/judge:$(printf '%064d' 0)"
jg_expect 8 "9f a supersedes line with the wrong sha256 still refuses"
rm -rf "$tmp"

jg_case
jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:30:00Z "nogo-cause: ci"
jg_nsha=$(jg_sha nogo1 judge)
jg_gov sup1 judge GO "$B" 2026-11-29T04:20:00Z "supersedes: nogo1/judge:$jg_nsha"
jg_expect 8 "9g a GO older than the NO-GO it names still refuses"
rm -rf "$tmp"

jg_case
jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:10:00Z "nogo-cause: ci"
{ grep -v '^mac: ' "$jg_bucket/nogo1/judge.md"; printf 'mac: 0000\n'; } > "$jg_bucket/nogo1/judge.new" && mv "$jg_bucket/nogo1/judge.new" "$jg_bucket/nogo1/judge.md"
jg_nsha=$(jg_sha nogo1 judge)
jg_gov sup1 judge GO "$B" 2026-11-29T04:20:00Z "supersedes: nogo1/judge:$jg_nsha"
jg_expect 8 "9h a ci NO-GO whose mac is tampered still refuses"
rm -rf "$tmp"

jg_case
jg_later=$(git -C "$tmp" commit-tree -p "$B" -m later "$B^{tree}")
jg_gov nogo1 judge NO-GO "$jg_later" 2026-11-29T04:10:00Z "nogo-cause: ci"
jg_nsha=$(jg_sha nogo1 judge)
jg_gov sup1 judge GO "$B" 2026-11-29T04:20:00Z "supersedes: nogo1/judge:$jg_nsha"
jg_expect 8 "9i a NO-GO at a later head is not cleared by a GO at this head"
rm -rf "$tmp"

jg_refuses() {
    jg_hand
    if [ "$jg_rc" -eq 8 ] && grep -qF -- "$2" "$jg_home/hand.err"; then pass; else
        fail "$1 (want rc 8 and '$2'; rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"
    fi
}

jg_nogo_edit() {
    local f="$jg_bucket/nogo1/judge.md" c jg_split
    c=$(cat "$f"; printf x); c="${c%x}"
    c="${c/pr: 1$'\n'/}"
    if [ "${1:-}" = split ]; then
        jg_split="${B:0:20}"$'\r'"${B:20}"
        c="${c/"$B"/$jg_split}"
    fi
    printf '%s' "$c" > "$f"
}

jg_fill() {
    local n=1
    while [ "$n" -le "$1" ]; do
        mkdir -p "$jg_bucket/fill-$n"
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT fill-%s - r\n\nwriter-session: fill\nwritten-at: 2026-01-01T00:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\nmac: %064d\n' \
            "$n" "$(printf 'f%039d' "$n")" 0 > "$jg_bucket/fill-$n/r.md"
        n=$((n + 1))
    done
}

jg_snap_shim() {
    local real; real=$(command -v mktemp)
    : > "$jg_home/snap.log"
    # shellcheck disable=SC2016  # the single-quoted text is the STUB's source
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\ncase " $* " in *go-verdict-snap*) [ "%s" != fail ] || exit 1 ;; esac\nexec %q "$@"\n' \
        "$jg_home/snap.log" "$1" "$real" > "$tmp/bin/mktemp"
    chmod +x "$tmp/bin/mktemp"
}

jg_case
jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:10:00Z
jg_nogo_edit split
jg_refuses "judge-go-cr-split-nogo: a NO-GO whose head a CR splits still refuses" "rules NO-GO for"
rm -rf "$tmp"

jg_sup_case ci
jg_fill 60
jg_snap_shim count
jg_hand
jg_snaps=$(grep -c go-verdict-snap "$jg_home/snap.log")
echo "judge-go-supersede-count: $jg_snaps snapshots over 60 unrelated records"
if [ "$jg_rc" -eq 0 ] && [ "$jg_out" = "sup1/judge" ]; then pass; else fail "judge-go-supersede-count: the superseding GO is taken (rc=$jg_rc out=$jg_out err=$(cat "$jg_home/hand.err"))"; fi
if [ "$jg_snaps" -lt 40 ]; then pass; else fail "judge-go-supersede-count: unrelated records are not snapshotted (got $jg_snaps, want under 40)"; fi
rm -rf "$tmp"

jg_case
real_node=$(command -v node)
# shellcheck disable=SC2016  # the single-quoted text is the STUB's source
printf '#!/usr/bin/env bash\n[ "${VS_MODE:-}" != scope ] || exit 3\nexec %q "$@"\n' "$real_node" > "$tmp/bin/node"
chmod +x "$tmp/bin/node"
jg_refuses "judge-go-select-fails: a failed selection refuses the GO" "verdict selection failed (rc 3) - the judge GO is refused"
rm -rf "$tmp"

jg_case
rm -f "$jg_bucket/j8/judge.md"
jg_fill 1
jg_snap_shim fail
jg_refuses "judge-go-snapshot-probe: a probe that cannot snapshot refuses" "cannot be read whole"
rm -rf "$tmp"

jg_src="$SCRIPT_DIR/review-round.sh"
jg_vsdir=$(grep -c 'VS_DIR=' "$jg_src")
jg_skips=$(grep -c 'verdict_skip "' "$jg_src")
# shellcheck disable=SC2016  # the grep pattern is literal source text
jg_oldcase=$(grep -c 'case " \$sel " in' "$jg_src")
if [ "$jg_vsdir" -eq 1 ] && [ "$jg_skips" -eq 5 ] && [ "$jg_oldcase" -eq 0 ]; then pass; else
    fail "judge-go-one-selector: one VS_DIR= line, five verdict_skip calls, no inline skip (got $jg_vsdir, $jg_skips, $jg_oldcase)"
fi

jg_case
jg_gov nogo1 judge NO-GO "$B" 2026-11-29T04:10:00Z
jg_nogo_edit
cat > "$jg_home/eio.cjs" <<'EIO'
const fs = require("fs");
const real = fs.readdirSync;
fs.readdirSync = function (p, ...a) {
  if (String(p).endsWith("/nogo1")) { fs.appendFileSync(process.env.EIO_FIRED, "x"); const e = new Error("EIO: i/o error, scandir"); e.code = "EIO"; throw e; }
  return real.call(this, p, ...a);
};
EIO
EIO_FIRED="$jg_home/eio.fired" NODE_OPTIONS="--require $jg_home/eio.cjs" jg_refuses "judge-go-unlisted-folder: a folder the selector cannot list is still read" "rules NO-GO for"
if [ -s "$jg_home/eio.fired" ]; then pass; else fail "judge-go-unlisted-folder: the forced listing failure fired"; fi
rm -rf "$tmp"

jg_case
mkdir -p "$jg_bucket/nogo1"
: > "$jg_bucket/nogo1/judge.md"
jg_refuses "judge-go-damaged-records: an empty record refuses" "nogo1/judge.md cannot be read whole"
rm -rf "$tmp"

jg_case
mkdir -p "$jg_bucket/nogo1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
{
    printf '# VERDICT nogo1 - judge\n\nwriter-session: judge-sess-1\nwritten-at: 2026-11-29T04:10:00Z\n\n## Verdict\n\n**NO-GO** for head `%s' "${B:0:20}"
    printf '\0'
    printf '%s`.\n\npr: 1\n' "${B:20}"
} > "$jg_bucket/nogo1/judge.md"
jg_refuses "judge-go-damaged-records: a record with a NUL inside the head refuses" "nogo1/judge.md cannot be read whole"
rm -rf "$tmp"

echo
echo "clear-review-marker tip rows: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
