#!/usr/bin/env bash
# evidence: the judge-go check takes a signed GO from a store of 120 unrelated verdict records after taking a whole-file snapshot of under 20 of them (the cheap selector still scans the folders for the head), and a NO-GO whose head a CR byte splits still refuses the GO
# verify: fix
# mutate: scripts/cr/review-round.sh::review-round: verdict selection failed (rc $vs_rc) - the judge GO is refused::+3
set -u
# not-shown: the real verdict store of 13,765 records and its timing, which the ticket measures after the merge, the full judge-go verb and macOS; gh is a stub that answers the one open PR (https://cli.github.com/manual/gh_pr_list)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
src="$repo/scripts/cr/review-round.sh"
[ -f "$src" ] || fail "review-round.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-11295.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/hm/.config/himmel" "$w/handover" "$w/bin" "$w/fx" || fail "no scratch tree"
printf '%064d\n' 7 > "$w/hm/.config/himmel/go-hmac.key"
chmod 600 "$w/hm/.config/himmel/go-hmac.key"

export HOME="$w/hm" HANDOVER_DIR="$w/handover" USER_SLUG=tuser
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
at=@
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture GIT_AUTHOR_EMAIL="fixture${at}fixture.invalid" GIT_COMMITTER_EMAIL="fixture${at}fixture.invalid"

fx="$w/fx"
(
    cd "$fx" \
        && git -c init.defaultBranch=main init -q \
        && git config commit.gpgsign false \
        && git remote add origin https://example.test/org/himmel.git \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git checkout -q -b feat/x
) || fail "no fixture repository"
cp -R "$repo/scripts" "$fx/scripts" || fail "no harness copy in the fixture"
B="$(git -C "$fx" rev-parse HEAD)"

cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] && { echo 1; exit 0; }
exit 1
EOF
chmod +x "$w/bin/gh"
real_mktemp="$(command -v mktemp)"
cat > "$w/bin/mktemp" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$w/mktemp.log"
exec "$real_mktemp" "\$@"
EOF
chmod +x "$w/bin/mktemp"
export PATH="$w/bin:$PATH"

lift() { awk -v n="$1" '$0 ~ ("^" n "\\(\\) [({]") {p=1} p {print} p && /^'"'"'$/ {q=1} p && /^[)}]$/ && (n != "verdict_select" || q) {exit}' "$src"; }
export HIMMEL_ROOT="$fx" branch=feat/x
_RR_GH=("$w/bin/gh")
# shellcheck disable=SC2329  # judge_go_record calls it
writer_session_line_ok() { [[ ${1#writer-session: } =~ ^[A-Za-z0-9-]+$ ]]; }
for fn in _origin_nwo pr_repo_nwo verdict_select verdict_skip verdict_sel_read record_binds nogo_superseded_by_go judge_go_record; do
    body="$(lift "$fn")"
    [ -n "$body" ] || continue
    eval "$body" || fail "cannot load $fn"
done
type judge_go_record >/dev/null 2>&1 || fail "judge_go_record is absent"
# shellcheck disable=SC1091
. "$fx/scripts/lib/handover-path.sh" || fail "no handover-path library"
# shellcheck disable=SC1091
. "$fx/scripts/lib/go-gate.sh" || fail "no go-gate library"

root="$(go_resolve_root "$fx")" && [ -n "$root" ] || fail "no handover root"
scope="$(cd "$fx" && go_verdict_scope "$fx" "$(pr_repo_nwo)")" && [ -n "$scope" ] || fail "no verdict scope"
store="$root/$scope/verdicts"

put() {
    local qid="$1" name="$2" word="$3" head="$4" pr="${5:-}" body mac
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    body="$(printf '# VERDICT %s - %s\n\nwriter-session: judge-sess-1\nwritten-at: 2026-11-29T04:18:42Z\n\n## Verdict\n\n**%s** for head `%s`.\n\n%s' "$qid" "$name" "$word" "$head" "${pr:+pr: 1
}"; printf x)"
    body="${body%x}"
    mac="$(printf '%s' "$body" | go_verdict_mac "$scope" "$qid" "$name")" || fail "no mac for $qid"
    mkdir -p "$store/$qid"
    { printf '%s' "$body"; printf 'mac: %s\n' "$mac"; } > "$store/$qid/$name.md"
}
put j1 judge GO "$B" pr
n=1
while [ "$n" -le 120 ]; do
    put "fill-$n" r GO "$(printf 'f%039d' "$n")"
    n=$((n + 1))
done

echo "== a signed GO among 120 unrelated verdict records"
: > "$w/mktemp.log"
out="$(cd "$fx" && judge_go_record "$B" "" 2>"$w/err")"; rc=$?
snaps="$(grep -c go-verdict-snap "$w/mktemp.log")"
echo "   rc $rc, took $out, $snaps snapshots"

echo "== the same store with a NO-GO whose head a CR byte splits"
split="${B:0:20}"$'\r'"${B:20}"
put n1 judge NO-GO "$B"
nf="$store/n1/judge.md"
c="$(cat "$nf"; printf x)"; c="${c%x}"
c="${c/"$B"/$split}"
printf '%s' "$c" > "$nf"
rc2=0
(cd "$fx" && judge_go_record "$B" "" >/dev/null 2>"$w/err2") || rc2=$?
echo "   rc $rc2"

bad=""
[ "$rc" -eq 0 ] && [ "$out" = "j1/judge" ] || bad="$bad go-not-taken"
[ "$snaps" -ge 1 ] && [ "$snaps" -lt 20 ] || bad="$bad snapshots-out-of-range($snaps)"
[ "$rc2" -eq 8 ] && grep -q 'rules NO-GO for' "$w/err2" || bad="$bad cr-split-nogo-not-refused"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
