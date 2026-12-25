#!/usr/bin/env bash
# evidence: on a repeat-stopped branch a later signed GO that supersedes the NO-GO and carries the repeat-ruling line is taken although an earlier folder holds a superseding GO without the line, and two such GOs without the line stay refused
# verify: fix
# mutate: scripts/cr/review-round.sh::    [ -z "$need_ruling" ] || usable="$ruled"
set -u
# not-shown: the round and thread checks of the judge-go verb before the record is read, which test-review-round-repeat.sh runs, the real verdict store and ledger, and macOS; gh is a stub that answers one open PR (https://cli.github.com/manual/gh_pr_list)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
src="$repo/scripts/cr/review-round.sh"
[ -f "$src" ] || fail "review-round.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-12885.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/hm/.config/himmel" "$w/handover" "$w/bin" "$w/fx" || fail "no scratch tree"
printf '%064d\n' 7 > "$w/hm/.config/himmel/go-hmac.key"
chmod 600 "$w/hm/.config/himmel/go-hmac.key"

export HOME="$w/hm" HANDOVER_DIR="$w/handover" USER_SLUG=tuser
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE CR_LEDGER HIMMEL_REPO
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
at=@
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture GIT_AUTHOR_EMAIL="fixture${at}fixture.invalid" GIT_COMMITTER_EMAIL="fixture${at}fixture.invalid"

fx="$w/fx"
br=fix/acme-7001-x
(
    cd "$fx" \
        && git -c init.defaultBranch=main init -q \
        && git config commit.gpgsign false \
        && git remote add origin https://example.test/org/himmel.git \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git checkout -q -b "$br"
) || fail "no fixture repository"
cp -R "$repo/scripts" "$fx/scripts" || fail "no harness copy in the fixture"
B="$(git -C "$fx" rev-parse HEAD)"

cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] || exit 1
echo 1
exit 0
EOF
chmod +x "$w/bin/gh"
export PATH="$w/bin:$PATH" GH_CMD="$w/bin/gh" GH="$w/bin/gh"

lift() { awk -v n="$1" '$0 ~ ("^" n "\\(\\) [({]") {p=1} p {print} p && /^'"'"'$/ {q=1} p && /^[)}]$/ && (n != "verdict_select" || q) {exit}' "$src"; }
export HIMMEL_ROOT="$fx" branch="$br"
_RR_GH=("$w/bin/gh")
# shellcheck disable=SC2329  # judge_go_record calls it
writer_session_line_ok() { [[ ${1#writer-session: } =~ ^[A-Za-z0-9-]+$ ]]; }
for fn in _origin_nwo pr_repo_nwo verdict_select verdict_skip verdict_sel_read record_binds nogo_superseded_by_go judge_go_record; do
    body="$(lift "$fn")"
    [ -n "$body" ] || fail "$fn is absent"
    eval "$body" || fail "cannot load $fn"
done
# shellcheck disable=SC1091
. "$fx/scripts/lib/handover-path.sh" || fail "no handover-path library"
# shellcheck disable=SC1091
. "$fx/scripts/lib/go-gate.sh" || fail "no go-gate library"

root="$(go_resolve_root "$fx")" && [ -n "$root" ] || fail "no handover root"
scope="$(cd "$fx" && go_verdict_scope "$fx" "$(pr_repo_nwo)")" && [ -n "$scope" ] || fail "no verdict scope"
store="$root/$scope/verdicts"

put() {
    local qid="$1" word="$2" at="$3" body mac x
    shift 3
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    body="$(printf '# VERDICT %s - judge\n\nwriter-session: judge-sess-1\nwritten-at: 2026-11-29T%s:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 1\n' "$qid" "$at" "$word" "$B"; printf x)"
    body="${body%x}"
    for x in "$@"; do body="$body$x"$'\n'; done
    mac="$(printf '%s' "$body" | go_verdict_mac "$scope" "$qid" judge)" || fail "no mac for $qid"
    mkdir -p "$store/$qid"
    { printf '%s' "$body"; printf 'mac: %s\n' "$mac"; } > "$store/$qid/judge.md"
}
take() { (cd "$fx" && judge_go_record "$B" "file:app.sh 3" 2>/dev/null); }

put n1 NO-GO 04:10 "nogo-cause: ci"
sup="supersedes: n1/judge:$(go_record_sha256 < "$store/n1/judge.md")"
put ga GO 04:20 "$sup"
put gb GO 04:30 "$sup"
echo "== two superseding GOs, neither with a repeat-ruling line"
out1="$(take)"; rc1=$?
echo "   rc $rc1, took ${out1:-nothing}"
put gb GO 04:30 "$sup" "repeat-ruling: cut drop the retry layer"
echo "== the later one carries the line"
out2="$(take)"; rc2=$?
echo "   rc $rc2, took ${out2:-nothing}"

bad=""
[ "$rc1" -ne 0 ] && [ -z "$out1" ] || bad="$bad unruled-go-taken"
[ "$rc2" -eq 0 ] && [ "$out2" = gb/judge ] || bad="$bad ruled-go-not-taken"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
