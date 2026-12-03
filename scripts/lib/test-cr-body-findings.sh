#!/usr/bin/env bash
# Tests for scripts/lib/coderabbit-body-findings.sh. Hermetic: gh
# is stubbed. Mirrors test-cr-merge-gate.sh's hermetic-stub / t() shape.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"

FIXDIR="$SCRIPT_DIR/fixtures/cr-body"
OUTSIDE_BODY="$FIXDIR/pr-1261-outside-diff-2.body.txt"   # real: outside=2 nitpick=0 additional=0 markers=2
NITPICK_BODY="$FIXDIR/pr-466-nitpick.body.txt"           # real: outside=0 nitpick=1 additional=0 markers=1
NITPICK_COLON_BODY="$FIXDIR/pr-2549-nitpick-colon.body.txt" # real: `Nitpick comments: 1`, `<summary>path: 1</summary>`

# ── synthetic fixtures (kept inline — small, one-off; NOT captured CodeRabbit
# output like the two files above) ──────────────────────────────────────────
# CLEAN: no Outside/Nitpick/Additional sections and no markers at all.
CLEAN_BODY='**Actionable comments posted: 0**'
# DRIFT-CANARY: contains the literal phrase "Outside diff" but the count never
# parses (no "(N)" immediately after "range comments") — the anti-silent-
# regression guard this reader exists to enforce (see coderabbit-body-findings.sh
# header). Must read as cannot-evaluate, never a silent outside=0.
DRIFT_BODY='Something changed. Outside diff range comments were noted but the section header lost its count during a CodeRabbit format change.'
# MARKERS-WITHOUT-SECTION: a per-comment cr-comment:v1:<id> marker present
# with NO section header at all — second canary (format drift: CodeRabbit
# said something, this reader parsed nothing).
MARKERS_NO_SECTION_BODY='All good. <!-- cr-comment:v1:deadbeef01 --> nothing else to report.'
# a substantive head body carrying ONE outside-diff finding + one
# marker (outside=1, markers=1, no drift). Seeds the "older review had a
# finding" side of the latest-substantive-wins cases below.
BODY_OUTSIDE1='**⚠️ Outside diff range comments (1)**

- <!-- cr-comment:v1:out1abc --> this finding is outside the diff hunk.'

UID_OK=136622811
UID_WRONG=999999
HEAD=abc123
PRIOR=oldsha1

RESP_DIR="$TMP/resp"; mkdir -p "$RESP_DIR"
export RESP_DIR

# mk_json_from_file/_str <out> <uid> <commit> <body-source> — build a
# one-review `pulls/.../reviews` payload the way GitHub actually shapes it
# (`.user.id`, `.commit_id`, `.body`).
mk_json_from_file() {
    jq -n --argjson uid "$2" --arg commit "$3" --rawfile body "$4" \
        '[{user:{id:$uid,login:"coderabbitai[bot]"}, commit_id:$commit, body:$body}]' > "$1" \
        || { echo "setup failed: $1" >&2; exit 1; }
}
mk_json_from_str() {
    jq -n --argjson uid "$2" --arg commit "$3" --arg body "$4" \
        '[{user:{id:$uid,login:"coderabbitai[bot]"}, commit_id:$commit, body:$body}]' > "$1" \
        || { echo "setup failed: $1" >&2; exit 1; }
}
# mk_two_page_reviews <out> <uid> <commit-a> <bodyfile-a> <commit-b> <bodyfile-b>
# — TWO separate top-level JSON-array documents concatenated in one file, the
# real `gh api ... --paginate` shape for a PR with more reviews than fit on
# one page (>30): each page is its own array on the stream, NOT one
# pre-merged array. Regression fixture for the codex CR finding that the
# reader's `type=="array"` canary read a multi-page stream as cannot-evaluate.
# submitted_at/id are seeded (page 2 LATER than page 1) so the latest-wins
# derivation is deterministic, the way a real payload always
# carries both fields.
mk_two_page_reviews() {
    jq -n --argjson uid "$2" --arg commit "$3" --rawfile body "$4" \
        '[{user:{id:$uid,login:"coderabbitai[bot]"}, commit_id:$commit, submitted_at:"2024-01-01T00:00:00Z", id:1001, body:$body}]' > "$1"
    jq -n --argjson uid "$2" --arg commit "$5" --rawfile body "$6" \
        '[{user:{id:$uid,login:"coderabbitai[bot]"}, commit_id:$commit, submitted_at:"2024-01-01T00:00:01Z", id:1002, body:$body}]' >> "$1"
}
# mk_two_head_reviews <out> <uid> <commit> <body1> <body2> — TWO bot reviews at
# the SAME head in ONE array (review 1 earlier id 2001, review 2 LATER id 2002,
# so review 2 is the "latest"). Inline body STRINGS (not files). Exercises the
# latest-SUBSTANTIVE-wins derivation: the older review's findings
# must NOT bleed into the chosen review's counts.
mk_two_head_reviews() {
    jq -n --argjson uid "$2" --arg commit "$3" --arg b1 "$4" --arg b2 "$5" \
        '[{user:{id:$uid,login:"coderabbitai[bot]"},commit_id:$commit,submitted_at:"2024-01-01T00:00:00Z",id:2001,body:$b1},
          {user:{id:$uid,login:"coderabbitai[bot]"},commit_id:$commit,submitted_at:"2024-01-01T00:00:01Z",id:2002,body:$b2}]' > "$1"
}

mk_json_from_file "$RESP_DIR/outside-1261.json"       "$UID_OK"    "$HEAD"  "$OUTSIDE_BODY"
mk_json_from_file "$RESP_DIR/nitpick-466.json"        "$UID_OK"    "$HEAD"  "$NITPICK_BODY"
mk_json_from_str  "$RESP_DIR/clean.json"              "$UID_OK"    "$HEAD"  "$CLEAN_BODY"
mk_json_from_str  "$RESP_DIR/drift-canary.json"       "$UID_OK"    "$HEAD"  "$DRIFT_BODY"
mk_json_from_str  "$RESP_DIR/markers-no-section.json" "$UID_OK"    "$HEAD"  "$MARKERS_NO_SECTION_BODY"
# prior-only: the outside-diff body attached to a review at an OLDER head
# (commit_id != HEAD) and NO review at HEAD at all.
mk_json_from_file "$RESP_DIR/prior-only.json"         "$UID_OK"    "$PRIOR" "$OUTSIDE_BODY"
mk_json_from_file "$RESP_DIR/nitpick-colon.json"      "$UID_OK"    "$HEAD"  "$NITPICK_COLON_BODY"
# outside-diff colon form: the real pr-1261 body with ONLY its count headers
# rewritten to the colon shape (no real colon-form outside-diff body exists yet).
OUTSIDE_COLON_BODY="$TMP/outside-colon.body.txt"
sed -e 's/Outside diff range comments (2)/Outside diff range comments: 2/' \
    -e 's/^\(> <summary>.*\) (1)<\/summary>/\1: 1<\/summary>/' "$OUTSIDE_BODY" > "$OUTSIDE_COLON_BODY"
mk_json_from_file "$RESP_DIR/outside-colon.json"      "$UID_OK"    "$HEAD"  "$OUTSIDE_COLON_BODY"
SEV_BODY="$FIXDIR/pr-5700-minor-comments.body.txt"
mk_json_from_file "$RESP_DIR/sev-minor.json"          "$UID_OK"    "$HEAD"  "$SEV_BODY"
sed 's/Minor comments: 1/Minor comments: 2/' "$SEV_BODY" > "$TMP/sev-header-high.body.txt"
mk_json_from_file "$RESP_DIR/sev-header-high.json"    "$UID_OK"    "$HEAD"  "$TMP/sev-header-high.body.txt"
sed 's/Minor comments: 1/Major comments: 1/' "$SEV_BODY" > "$TMP/sev-header-word.body.txt"
mk_json_from_file "$RESP_DIR/sev-header-word.json"    "$UID_OK"    "$HEAD"  "$TMP/sev-header-word.body.txt"
for SEV_WORD in Major Critical; do
    sed -e "s/Minor comments: 1/$SEV_WORD comments: 1/" -e "s/<\/picture> Minor\*\*/<\/picture> $SEV_WORD**/" "$SEV_BODY" > "$TMP/sev-$SEV_WORD.body.txt"
    mk_json_from_file "$RESP_DIR/sev-$SEV_WORD.json"  "$UID_OK"    "$HEAD"  "$TMP/sev-$SEV_WORD.body.txt"
done
{ cat "$SEV_BODY"; printf '%s\n' '<details>' '<summary><picture><img src="x" alt=""></picture> Blocker comments: 1</summary>' "\`5-5\`: **<picture><img src=\"x\" alt=\"\"></picture> Blocker**" '' '<!-- cr-comment:v1:feedbeef0001 -->' '</details>'; } > "$TMP/sev-unknown-section.body.txt"
mk_json_from_file "$RESP_DIR/sev-unknown-section.json" "$UID_OK"   "$HEAD"  "$TMP/sev-unknown-section.body.txt"
mk_json_from_file "$RESP_DIR/sev-prior.json"          "$UID_OK"    "oldsha1" "$SEV_BODY"
SEV_SEP_BODY="$FIXDIR/test-pr-5890-minor-comments-separators.body.txt"
mk_json_from_file "$RESP_DIR/sev-sep.json"            "$UID_OK"    "$HEAD"  "$SEV_SEP_BODY"
sed 's/Minor comments: 20/Minor comments: 21/' "$SEV_SEP_BODY" > "$TMP/sev-sep-header-high.body.txt"
mk_json_from_file "$RESP_DIR/sev-sep-header-high.json" "$UID_OK"   "$HEAD"  "$TMP/sev-sep-header-high.body.txt"
ADD_UNV_BODY="$FIXDIR/pr-5929-additional-unverified.body.txt"
grep -A1 '[*][*]Unverified finding[*][*]' "$ADD_UNV_BODY" > "$TMP/add-unv-snippet.txt"
printf '%s\n' '<!-- cr-comment:v1:ffff000011112222 -->' > "$TMP/add-unv-extra-marker.txt"
mk_json_from_file "$RESP_DIR/add-unv.json"            "$UID_OK"    "$HEAD"  "$ADD_UNV_BODY"
mk_json_from_file "$RESP_DIR/add-unv-prior.json"      "$UID_OK"    "oldsha1" "$ADD_UNV_BODY"
sed 's/Additional comments: 1/Additional comments: 2/' "$ADD_UNV_BODY" > "$TMP/add-unv-addcount.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-addcount.json"   "$UID_OK"    "$HEAD"  "$TMP/add-unv-addcount.body.txt"
sed 's/Minor comments: 1/Minor comments: 2/' "$ADD_UNV_BODY" > "$TMP/add-unv-minorcount.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-minorcount.json" "$UID_OK"    "$HEAD"  "$TMP/add-unv-minorcount.body.txt"
sed "/\`351-354\`/s/<\/picture> Minor\*\*/<\/picture> Moderate**/" "$ADD_UNV_BODY" > "$TMP/add-unv-unknownsev.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-unknownsev.json" "$UID_OK"    "$HEAD"  "$TMP/add-unv-unknownsev.body.txt"
sed '/cr-comment:v1:ab2b2d71f21e962ee405fca9/r '"$TMP/add-unv-extra-marker.txt" "$ADD_UNV_BODY" > "$TMP/add-unv-extramarker.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-extramarker.json" "$UID_OK"   "$HEAD"  "$TMP/add-unv-extramarker.body.txt"
grep -v -e '[*][*]Unverified finding[*][*]' -e 'Verification ran but could not confirm' "$ADD_UNV_BODY" > "$TMP/add-unv-stray-verified.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-stray-verified.json" "$UID_OK" "$HEAD" "$TMP/add-unv-stray-verified.body.txt"
sed '/cr-comment:v1:ab2b2d/r '"$TMP/add-unv-snippet.txt" "$TMP/add-unv-stray-verified.body.txt" > "$TMP/add-unv-label-after-marker.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-label-after-marker.json" "$UID_OK" "$HEAD" "$TMP/add-unv-label-after-marker.body.txt"
sed '/^[*][*]Require an explicit first-attempt value/r '"$TMP/add-unv-snippet.txt" "$TMP/add-unv-stray-verified.body.txt" > "$TMP/add-unv-label-not-first.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-label-not-first.json" "$UID_OK" "$HEAD" "$TMP/add-unv-label-not-first.body.txt"
sed 's/Additional comments: 1/Nitpick comments: 1/' "$ADD_UNV_BODY" > "$TMP/add-unv-as-nitpick.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-as-nitpick.json" "$UID_OK"    "$HEAD"  "$TMP/add-unv-as-nitpick.body.txt"
sed "/^\`351-354\`/r $TMP/add-unv-snippet.txt" "$ADD_UNV_BODY" > "$TMP/add-unv-in-minor.body.txt"
mk_json_from_file "$RESP_DIR/add-unv-in-minor.json"   "$UID_OK"    "$HEAD"  "$TMP/add-unv-in-minor.body.txt"
mk_json_from_str  "$RESP_DIR/colon-malformed.json"    "$UID_OK"    "$HEAD"  "<summary>Nitpick comments: one</summary> <!-- cr-comment:v1:abc123 -->"
mk_json_from_str  "$RESP_DIR/colon-suffix-1.json"     "$UID_OK"    "$HEAD"  "<summary>Nitpick comments: 1.5</summary> <!-- cr-comment:v1:abc123 -->"
mk_json_from_str  "$RESP_DIR/colon-suffix-2.json"     "$UID_OK"    "$HEAD"  "<summary>Nitpick comments: 1foo</summary> <!-- cr-comment:v1:abc123 -->"
echo '[]' > "$RESP_DIR/zero-reviews.json"
echo '{}' > "$RESP_DIR/non-array.json"
# identity: right body, WRONG user.id at head -> must be treated as no review.
mk_json_from_file "$RESP_DIR/identity-wrong-id.json"  "$UID_WRONG" "$HEAD"  "$OUTSIDE_BODY"
# two-page: a >30-review PR's --paginate output is TWO top-level arrays on
# the stream (page 1: the nitpick review, page 2: the outside-diff review),
# both at HEAD -> the flatten must combine them into one review set, not
# read the multi-document stream as cannot-evaluate.
mk_two_page_reviews "$RESP_DIR/two-page.json" "$UID_OK" "$HEAD" "$NITPICK_BODY" "$HEAD" "$OUTSIDE_BODY"
# ── latest-substantive-wins fixtures ───────────────────────────
# (1) two head reviews: OLDER carries outside(1)+marker, LATER is substantive
#     but clean -> latest SUBSTANTIVE (the clean one) wins -> outside=0. This
#     is the false-BLOCK fix: the old SUM gave outside=1 and could never clear.
mk_two_head_reviews "$RESP_DIR/two-head-clean-latest.json" "$UID_OK" "$HEAD" "$BODY_OUTSIDE1" "$CLEAN_BODY"
# (2) two head reviews: OLDER carries outside(1)+marker, LATER has an EMPTY
#     body (the PR #1583 shape) -> the empty LATER review is NOT substantive,
#     so the OLDER substantive one wins -> outside=1. Naive latest-wins would
#     read the empty body and false-GREEN to outside=0; the filter stops that.
mk_two_head_reviews "$RESP_DIR/two-head-empty-latest.json" "$UID_OK" "$HEAD" "$BODY_OUTSIDE1" ""
# (3) all head reviews empty (NONE substantive) -> counts 0 but a stderr NOTE
#     flags it (NOT silently green). head_reviews still counts the reviews.
mk_two_head_reviews "$RESP_DIR/two-head-all-empty.json" "$UID_OK" "$HEAD" "" ""
# (4) prior_outside unchanged alongside the new head derivation: an OLDER-head
#     outside-diff review (outside=2) + a clean substantive review AT head ->
#     outside=0 (head clean), prior_outside=2 (summed across non-head commits,
#     untouched by the head change).
jq -n --argjson uid "$UID_OK" --arg head "$HEAD" --arg prior "$PRIOR" \
    --rawfile pbody "$OUTSIDE_BODY" --arg hbody "$CLEAN_BODY" \
    '[{user:{id:$uid,login:"coderabbitai[bot]"},commit_id:$prior,submitted_at:"2024-01-01T00:00:00Z",id:3001,body:$pbody},
      {user:{id:$uid,login:"coderabbitai[bot]"},commit_id:$head,submitted_at:"2024-01-01T00:00:01Z",id:3002,body:$hbody}]' \
    > "$RESP_DIR/prior-plus-clean-head.json"

# ── stub gh ──────────────────────────────────────────────────────────────────
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_STUB_LOG:?}"
case "${GH_STUB_MODE:?}" in
  error) exit 1 ;;
esac
case "$1 $2" in
  "api repos/o/r/pulls/42/reviews"*)
    cat "${RESP_DIR:?}/$GH_STUB_MODE.json" ;;
  *) echo '{}' ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

# shellcheck disable=SC1091
. "$SCRIPT_DIR/coderabbit-body-findings.sh"

pass=0; fail=0
t() { # t <name> <GH_STUB_MODE> <expected-rc> [<expected-stdout-line>]
    local name="$1" mode="$2" want="$3" want_out="${4:-}" rc=0 out
    export GH_STUB_MODE="$mode"
    export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
    out=$(cr_body_findings o r 42 "$HEAD" 2>"$TMP/err-$name") || rc=$?
    if [ "$rc" != "$want" ]; then
        fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want) out='$out'"
        sed 's/^/  err: /' "$TMP/err-$name"
        return
    fi
    if [ -n "$want_out" ] && [ "$out" != "$want_out" ]; then
        fail=$((fail+1)); echo "FAIL $name (stdout mismatch) got='$out' want='$want_out'"
        return
    fi
    pass=$((pass+1)); echo "ok   $name"
}

t outside-diff-pr1261-parses-at-head          outside-1261        0 "outside=2 nitpick=0 additional=0 prior_outside=0 markers=2 head_reviews=1 substantive=1"
t nitpick-pr466-parses-at-head                nitpick-466         0 "outside=0 nitpick=1 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
# colon-count headers (real PR #2549 body); the old paren form is unchanged above.
t nitpick-colon-form-counts-1                 nitpick-colon       0 "outside=0 nitpick=1 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t outside-colon-form-counts-2                 outside-colon       0 "outside=2 nitpick=0 additional=0 prior_outside=0 markers=2 head_reviews=1 substantive=1"
t severity-minor-section-counts-1             sev-minor           0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t severity-minor-separators-between-findings-counts-20 sev-sep     0 "outside=20 nitpick=0 additional=0 prior_outside=0 markers=20 head_reviews=1 substantive=1"
t severity-minor-separators-header-n-above-entries-blocks sev-sep-header-high 2
t severity-major-section-counts-1             sev-Major           0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t severity-critical-section-counts-1          sev-Critical        0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t severity-unknown-section-beside-known-blocks sev-unknown-section 2
t severity-prior-head-counted                 sev-prior           0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
t severity-header-n-above-entries-blocks      sev-header-high     2
t severity-header-word-differs-from-entry-blocks sev-header-word  2
t additional-unverified-pr5929-counts             add-unv                    0 "outside=1 nitpick=0 additional=1 prior_outside=0 markers=2 head_reviews=1 substantive=1"
t additional-unverified-header-above-markers       add-unv-addcount           2
t additional-unverified-minor-header-above-entry   add-unv-minorcount         2
t additional-unverified-unknown-severity-word      add-unv-unknownsev         2
t additional-unverified-extra-marker               add-unv-extramarker        2
t additional-verified-stray-severity-blocks        add-unv-stray-verified     2
t additional-unverified-label-after-marker-blocks  add-unv-label-after-marker 2
t additional-unverified-label-not-first-line-blocks add-unv-label-not-first   2
t nitpick-unverified-stray-severity-blocks         add-unv-as-nitpick         2
t colon-malformed-count-blocks                colon-malformed     2
t colon-decimal-count-blocks                  colon-suffix-1      2
t colon-alnum-suffix-count-blocks             colon-suffix-2      2
t clean-body-all-zero                        clean               0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=1 substantive=1"
# anti-drift canaries — the whole point of this reader. rc 2: POSITIVE
# evidence of an unparseable finding (the body SHOWS a section keyword but
# won't parse), never a false 0/"pass" (which would be rc 1's territory —
# reserved for INFRASTRUCTURE failures, see the gh-error/non-array cases
# below).
t drift-canary-no-count-blocks                drift-canary        2
t markers-without-section-blocks              markers-no-section  2
# delta A2: an older head's outside-diff findings feed
# prior_outside, not outside — there is no review AT head at all here.
t prior-head-only-outside-not-counted-at-head prior-only          0 "outside=0 nitpick=0 additional=0 prior_outside=2 markers=0 head_reviews=0 substantive=0"
t zero-reviews-at-head-allows                 zero-reviews        0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=0 substantive=0"
# INFRASTRUCTURE cannot-evaluate (rc 1) — the query itself gave nothing to
# parse, distinct from the rc 2 canaries above which DID have a body to read.
t non-array-payload-blocks                    non-array           1
t gh-api-error-blocks                         error               1
# right body, wrong creator id -> not CodeRabbit, all zero.
t identity-wrong-user-id-treated-as-no-review identity-wrong-id   0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=0 substantive=0"
# codex CR: `--paginate` on a >30-review PR emits TWO top-level arrays on the
# stream, not one merged array — the flatten (`jq -s 'add // []'`) must
# combine both pages' reviews into one result, not read the multi-document
# stream as cannot-evaluate. Both reviews here are at HEAD and substantive, so
# under the LATER page (the outside-diff review, id 1002) is the
# chosen one; head_reviews=2 still proves both pages were flattened in.
t two-page-reviews-flatten-and-pick-latest    two-page            0 "outside=2 nitpick=0 additional=0 prior_outside=0 markers=2 head_reviews=2 substantive=2"
# latest SUBSTANTIVE head review wins, not the sum.
# (1) false-BLOCK fix: older review outside(1), later substantive+clean ->
#     outside=0 (the old SUM gave 1 and could never clear without moving head).
t two-head-clean-latest-wins                  two-head-clean-latest   0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=2 substantive=2"
# (2) false-GREEN guard (PR #1583 shape): older outside(1), later EMPTY body ->
#     the empty later review is skipped, the older substantive one wins ->
#     outside=1. Naive latest-wins on the empty body would false-GREEN to 0.
t two-head-empty-latest-keeps-finding         two-head-empty-latest  0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=2 substantive=1"
# (3) prior_outside unchanged alongside the new head derivation: older-head
#     outside=2 + a clean substantive review at head -> outside=0, prior_outside=2.
t prior-plus-clean-head-prior-outside         prior-plus-clean-head  0 "outside=0 nitpick=0 additional=0 prior_outside=2 markers=0 head_reviews=1 substantive=1"
# (4) all head reviews empty (none substantive) -> counts 0, head_reviews counts
#     them, rc 0 — NOT silently green (a stderr note flags it; checked below).
t two-head-all-empty-note                     two-head-all-empty     0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=2 substantive=0"

# zero-head-reviews note lands on stderr (both the truly-empty and the
# prior-only-no-head-review cases).
grep -qi "no CodeRabbit review at head" "$TMP/err-zero-reviews-at-head-allows" \
    || { echo "FAIL missing zero-head-review stderr note (zero-reviews)"; fail=$((fail+1)); }
grep -qi "no CodeRabbit review at head" "$TMP/err-prior-head-only-outside-not-counted-at-head" \
    || { echo "FAIL missing zero-head-review stderr note (prior-only)"; fail=$((fail+1)); }
# head reviews existed but NONE was substantive (all empty bodies)
# -> a stderr note must flag it so the all-zero output is not silently green.
grep -qi "none carried a substantive body" "$TMP/err-two-head-all-empty-note" \
    || { echo "FAIL missing all-empty-substantive stderr note"; fail=$((fail+1)); }

# ── per-finding outside-diff extraction ─────────────────────────
# cr_body_outside_findings emits one TSV row per outside-diff finding:
#   id <TAB> sev <TAB> file <TAB> line <TAB> title
# id = cr-od-<12 hex of sha256(file US line US title)>; the LINE is the literal
# token (a range like 80-91 stays a string); the FILE is the full path.
# The expected ids below were computed with an independent shell recipe
# (printf file US line US title | sha256sum | cut -c1-12), not by the reader.
OD_BQ="$FIXDIR/pr-777-outside-diff-blockquote.body.txt"       # real #777 80d070db: > layout, Minor
OD_RANGE="$FIXDIR/pr-777-outside-the-diff-range.body.txt"     # real #777 a9836768: plain layout, "Outside the diff (1)", range line, Major
OD_BASENAME="$FIXDIR/pr-888-outside-diff-basename.body.txt"   # real #888 3b7cd149: basename in <summary>, full path on the path line
OD_LEGACY="$FIXDIR/pr-1261-outside-diff-2.body.txt"           # real #1261: per-file <summary>, `7-20`: line form
TAB=$(printf '\t')
mk_json_from_file "$RESP_DIR/od-bq.json"       "$UID_OK" "$HEAD" "$OD_BQ"
mk_json_from_file "$RESP_DIR/od-range.json"    "$UID_OK" "$HEAD" "$OD_RANGE"
mk_json_from_file "$RESP_DIR/od-basename.json" "$UID_OK" "$HEAD" "$OD_BASENAME"
mk_json_from_file "$RESP_DIR/od-legacy.json"   "$UID_OK" "$HEAD" "$OD_LEGACY"
# The SAME finding rendered without the "> " blockquote prefix must yield the
# same id (R12): the id keys on file/line/title, never on the layout.
sed 's/^> \{0,1\}//' "$OD_BQ" > "$TMP/od-bq-dequoted.txt"
mk_json_from_file "$RESP_DIR/od-bq-dequoted.json" "$UID_OK" "$HEAD" "$TMP/od-bq-dequoted.txt"
mk_json_from_file "$RESP_DIR/od-wrong-id.json"    "$UID_WRONG" "$HEAD" "$OD_BQ"
# Header says (2) but only one finding parses out: count mismatch = format drift.
sed 's/Outside diff range comments (1)/Outside diff range comments (2)/' "$OD_BQ" > "$TMP/od-bq-count2.txt"
mk_json_from_file "$RESP_DIR/od-count-mismatch.json" "$UID_OK" "$HEAD" "$TMP/od-bq-count2.txt"
# Header present, but no finding body follows it: nothing extractable.
mk_json_from_str "$RESP_DIR/od-header-only.json" "$UID_OK" "$HEAD" '**⚠️ Outside diff range comments (1)**

nothing else survived a format change'
# The selector is SHARED with cr_body_findings: an older head review carrying an
# outside finding is superseded by a later substantive clean review.
mk_two_head_reviews "$RESP_DIR/od-two-head-clean-latest.json" "$UID_OK" "$HEAD" "$(cat "$OD_BQ")" "$CLEAN_BODY"
mk_json_from_str "$RESP_DIR/od-clean.json" "$UID_OK" "$HEAD" "$CLEAN_BODY"
# CodeRabbit's "## Follow-up Comments" layout (real PR #4269 46aec573):
# findings are <details> blocks with an "Outside diff" badge, no (N) header.
OD_FOLLOWUP="$FIXDIR/pr-4269-followup-comments.body.txt"
mk_json_from_file "$RESP_DIR/od-followup.json" "$UID_OK" "$HEAD" "$OD_FOLLOWUP"
# A Follow-up Comments header with no parseable finding stays format drift.
mk_json_from_str "$RESP_DIR/od-followup-header-only.json" "$UID_OK" "$HEAD" '## Follow-up Comments

nothing else survived a format change'
# A badge with no path/line/title lines under it: the count says 1, nothing parses out.
mk_json_from_str "$RESP_DIR/od-followup-badge-only.json" "$UID_OK" "$HEAD" '## Follow-up Comments

<details>
<summary><sub><picture><img alt="Outside diff" src="x" /></picture></sub> Something.</summary>
</details>'
# A Follow-up badge of a kind this reader does not know: not silently ignored.
sed 's/alt="Outside diff" src="https:\/\/storage.googleapis.com\/coderabbit_public_assets\/review-finding-badges-v1\/outside-diff.svg"/alt="Potential issue" src="x"/' "$OD_FOLLOWUP" > "$TMP/od-followup-other-badge.txt"
mk_json_from_file "$RESP_DIR/od-followup-other-badge.json" "$UID_OK" "$HEAD" "$TMP/od-followup-other-badge.txt"
mk_json_from_file "$RESP_DIR/od-followup-prior.json" "$UID_OK" "oldsha1" "$OD_FOLLOWUP"
# The same unknown-badge body on a PRIOR head: drift there must not read as clean.
mk_json_from_file "$RESP_DIR/od-followup-other-badge-prior.json" "$UID_OK" "oldsha1" "$TMP/od-followup-other-badge.txt"
# A finding that lost its source link must not borrow a blob link from a later section.
sed '/^\[Open the source location\]/d' "$OD_FOLLOWUP" > "$TMP/od-followup-no-link.txt"
printf '\n[elsewhere](https://github.com/o/r/blob/abc/other.sh#L1)\n' >> "$TMP/od-followup-no-link.txt"
mk_json_from_file "$RESP_DIR/od-followup-no-link.json" "$UID_OK" "$HEAD" "$TMP/od-followup-no-link.txt"
# A Follow-up section holding only a Nitpick badge (real PR #4291 review
# 5709661095 at 74a82fc8) is a non-blocking nit, not drift.
NIT_FOLLOWUP="$FIXDIR/pr-4291-followup-nitpick.body.txt"
mk_json_from_file "$RESP_DIR/fu-nitpick.json" "$UID_OK" "$HEAD" "$NIT_FOLLOWUP"
mk_json_from_file "$RESP_DIR/fu-nitpick-prior.json" "$UID_OK" "oldsha1" "$NIT_FOLLOWUP"
# The same body with its badge of a kind this reader does not know, at head and on a prior head.
sed 's/alt="Nitpick"/alt="Potential issue"/' "$NIT_FOLLOWUP" > "$TMP/fu-nitpick-other-badge.txt"
mk_json_from_file "$RESP_DIR/fu-nitpick-other-badge.json" "$UID_OK" "$HEAD" "$TMP/fu-nitpick-other-badge.txt"
mk_json_from_file "$RESP_DIR/fu-nitpick-other-badge-prior.json" "$UID_OK" "oldsha1" "$TMP/fu-nitpick-other-badge.txt"
# One Outside-diff finding (the 4269 body) plus the 4291 Nitpick finding in one Follow-up section.
awk '/^<details>$/{f=1} f{print} f&&/^<\/blockquote><\/details>$/{exit}' "$NIT_FOLLOWUP" > "$TMP/fu-nit-block.txt"
sed '/^## Follow-up Comments[ ]*$/r '"$TMP/fu-nit-block.txt" "$OD_FOLLOWUP" > "$TMP/fu-mixed.txt"
mk_json_from_file "$RESP_DIR/fu-mixed.json" "$UID_OK" "$HEAD" "$TMP/fu-mixed.txt"
mk_json_from_file "$RESP_DIR/fu-mixed-prior.json" "$UID_OK" "oldsha1" "$TMP/fu-mixed.txt"
# A finding in any shape other than the two known badges must still block a
# Follow-up section that holds a Nitpick. CodeRabbit's one-marker-per-finding
# count (cr-comment:v1:) is the shape-independent census.
NB="$TMP/fu-nit-block.txt"
awk '/^<details>$/{f=1} f{print} f&&/^<\/blockquote><\/details>$/{exit}' "$OD_FOLLOWUP" > "$TMP/fu-od-block.txt"
OB="$TMP/fu-od-block.txt"
# mk_fu_pair <name> <body-file>: head and prior-head payloads of one body
mk_fu_pair() {
    mk_json_from_file "$RESP_DIR/$1.json" "$UID_OK" "$HEAD" "$2"
    mk_json_from_file "$RESP_DIR/$1-prior.json" "$UID_OK" "oldsha1" "$2"
}
# mk_fu_body <out> <block-file>...: the Follow-up header, then the blocks
mk_fu_body() {
    local out="$1"; shift
    # read-sink-ok: the blocks are this suite's own fixture files under its mktemp dir
    { printf '## Follow-up Comments\n\n'; cat "$@"; } > "$out"
}
# an unknown badge beside a known Nitpick
sed 's/alt="Outside diff"/alt="Potential issue"/' "$OB" > "$TMP/fu-ob-unknown.txt"
mk_fu_body "$TMP/fu-unk-beside-known.txt" "$NB" "$TMP/fu-ob-unknown.txt"
mk_fu_pair fu-unk-beside-known "$TMP/fu-unk-beside-known.txt"
# a finding block whose summary badge is a bare <picture>, and one with a plain <summary>
sed '/alt="Outside diff"/{s/<summary><sub><picture>/<summary><picture>/;s/alt="Outside diff"/alt="Potential issue"/;}' "$OB" > "$TMP/fu-ob-pic.txt"
mk_fu_body "$TMP/fu-pic-beside-nit.txt" "$NB" "$TMP/fu-ob-pic.txt"
mk_fu_pair fu-pic-beside-nit "$TMP/fu-pic-beside-nit.txt"
sed '/alt="Outside diff"/s/<summary><sub><picture>.*<\/picture><\/sub>/<summary>/' "$OB" > "$TMP/fu-ob-plain.txt"
mk_fu_body "$TMP/fu-plain-beside-nit.txt" "$NB" "$TMP/fu-ob-plain.txt"
mk_fu_pair fu-plain-beside-nit "$TMP/fu-plain-beside-nit.txt"
# a malformed (no source link) Outside-diff block beside a Nitpick, and a Nitpick after it
sed '/^\[Open the source location\]/d' "$OB" > "$TMP/fu-ob-nolink.txt"
mk_fu_body "$TMP/fu-od-malformed-nit.txt" "$NB" "$TMP/fu-ob-nolink.txt"
mk_fu_pair fu-od-malformed-nit "$TMP/fu-od-malformed-nit.txt"
mk_fu_body "$TMP/fu-nit-after-incomplete.txt" "$TMP/fu-ob-nolink.txt" "$NB"
mk_fu_pair fu-nit-after-incomplete "$TMP/fu-nit-after-incomplete.txt"
# a Nitpick between two Outside-diff blocks
mk_fu_body "$TMP/fu-sandwich.txt" "$OB" "$NB" "$OB"
mk_fu_pair fu-sandwich "$TMP/fu-sandwich.txt"
# unparseable legacy Outside-diff text beside a Nitpick-only Follow-up section
{ cat "$NIT_FOLLOWUP"; printf '\nOutside diff range comments were noted but lost their count.\n'; } > "$TMP/fu-legacy-unparse-nit.txt"
mk_fu_pair fu-legacy-unparse-nit "$TMP/fu-legacy-unparse-nit.txt"
# the same legacy text with NO Follow-up header: a prior body that reads as on main
mk_json_from_str "$RESP_DIR/fu-legacy-bare-prior.json" "$UID_OK" "oldsha1" "$DRIFT_BODY"
# a header variant (a count after it) with a Nitpick and an unknown badge
sed 's/^## Follow-up Comments[ ]*$/## Follow-up Comments (2)/' "$TMP/fu-unk-beside-known.txt" > "$TMP/fu-hdr-variant.txt"
mk_fu_pair fu-hdr-variant "$TMP/fu-hdr-variant.txt"
# A body mixing the Follow-up layout with a legacy section is drift: the whole
# body is censused, so nothing after a legacy summary goes uncounted.
printf '<details>\n<summary>⚠️ Outside diff range comments (1)</summary>\n</details>\n\n' > "$TMP/fu-legacy-summary.txt"
# a Nitpick, then a legacy summary, then an unknown badge
mk_fu_body "$TMP/fu-nit-legacy-unk.txt" "$NB" "$TMP/fu-legacy-summary.txt" "$TMP/fu-ob-unknown.txt"
mk_fu_pair fu-nit-legacy-unk "$TMP/fu-nit-legacy-unk.txt"
# a good Outside-diff badge beside an unknown badge past a legacy summary
mk_fu_body "$TMP/fu-od-legacy-unk.txt" "$OB" "$TMP/fu-legacy-summary.txt" "$TMP/fu-ob-unknown.txt"
mk_fu_pair fu-od-legacy-unk "$TMP/fu-od-legacy-unk.txt"
# a plain-summary finding titled like a legacy header, beside a Nitpick
sed '/alt="Outside diff"/{s/<summary><sub><picture>.*<\/picture><\/sub>/<summary>/;s/<\/summary>/ Nitpick comments (1)<\/summary>/;}' "$OB" > "$TMP/fu-ob-plain-title.txt"
mk_fu_body "$TMP/fu-plain-title-legacy.txt" "$NB" "$TMP/fu-ob-plain-title.txt"
mk_fu_pair fu-plain-title-legacy "$TMP/fu-plain-title-legacy.txt"
# alt="Nitpick" quoted in a title, behind an unknown badge
sed 's/alt="Nitpick"/alt="Potential issue"/;/<summary><sub><picture>/s/<\/picture><\/sub>/<\/picture><\/sub> alt="Nitpick"/' "$NIT_FOLLOWUP" > "$TMP/fu-nit-in-title.txt"
mk_fu_pair fu-nit-in-title "$TMP/fu-nit-in-title.txt"

# to <name> <GH_STUB_MODE> <expected-rc> <expected-stdout>
to() {
    local name="$1" mode="$2" want="$3" want_out="$4" rc=0 out
    export GH_STUB_MODE="$mode"
    export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
    out=$(cr_body_outside_findings o r 42 "$HEAD" 2>"$TMP/err-$name") || rc=$?
    if [ "$rc" != "$want" ]; then
        fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want) out='$out'"
        sed 's/^/  err: /' "$TMP/err-$name"
        return
    fi
    if [ "$out" != "$want_out" ]; then
        fail=$((fail+1)); echo "FAIL $name (stdout mismatch)"
        echo "  got:  $(printf '%s' "$out" | tr '\n\t' '|~')"
        echo "  want: $(printf '%s' "$want_out" | tr '\n\t' '|~')"
        return
    fi
    pass=$((pass+1)); echo "ok   $name"
}
# top <name> <GH_STUB_MODE> <expected-rc> <expected-stdout>: cr_body_outside_findings
# for a PRIOR head, the way the thread recorder calls it
top() {
    local name="$1" mode="$2" want="$3" want_out="$4" rc=0 out
    export GH_STUB_MODE="$mode"
    export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
    out=$(cr_body_outside_findings o r 42 oldsha1 2>"$TMP/err-$name") || rc=$?
    if [ "$rc" != "$want" ] || [ "$out" != "$want_out" ]; then
        fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want) out='$out'"
        return
    fi
    pass=$((pass+1)); echo "ok   $name"
}
OD_BQ_ROW="cr-od-39c3193c8945${TAB}sug${TAB}.pre-commit-config.yaml${TAB}459${TAB}Keep \`context7-mcp\` in the description-cap gate."
OD_RANGE_ROW="cr-od-2b1a31ba0692${TAB}imp${TAB}marketplace/plugins/himmel-ops/README.md${TAB}80-91${TAB}Use the installed \`lean-skills\` namespace in Minerva hand-offs."
OD_BASENAME_ROW="cr-od-8ed0fb1cf579${TAB}imp${TAB}templates/luna-second-brain/scripts/upgrade.sh${TAB}427${TAB}Make the snapshot baseline support format equivalence."
OD_LEGACY_ROWS="cr-od-eeba561a5fa4${TAB}sug${TAB}scripts/codex/sanitize-plugin-hooks.ps1${TAB}7-20${TAB}Qualify the legacy parser behavior by Codex version.
cr-od-588006168ade${TAB}sug${TAB}scripts/codex/sanitize-plugin-hooks.sh${TAB}4-20${TAB}Qualify the legacy parser behavior by Codex version."
to od-blockquote-layout        od-bq             0 "$OD_BQ_ROW"
to od-plain-layout-same-id     od-bq-dequoted    0 "$OD_BQ_ROW"
to od-range-line-and-the-diff  od-range          0 "$OD_RANGE_ROW"
to od-full-path-not-basename   od-basename       0 "$OD_BASENAME_ROW"
to od-legacy-per-file-summary  od-legacy         0 "$OD_LEGACY_ROWS"
to od-header-count-mismatch    od-count-mismatch 2 ""
to od-header-without-finding   od-header-only    2 ""
to od-clean-body-no-rows       od-clean          0 ""
to od-shared-selector-later-clean-wins od-two-head-clean-latest 0 ""
to od-wrong-user-id-no-rows    od-wrong-id       0 ""
OD_FOLLOWUP_ROW="cr-od-4bf4bd0d34fe${TAB}sug${TAB}scripts/guardrails/test-guardrail-posix-paths.sh${TAB}18-35${TAB}Make the expected-deny graphify checks fail on the fence's abnormal-exit deny."
OD_SEV_ROW="cr-od-5ce5dda0e5d7${TAB}sug${TAB}scripts/ci/check-flags.sh${TAB}101-101${TAB}Do not drop Git-quoted filenames in the scan list."
to od-severity-minor-section-row            sev-minor                  0 "$OD_SEV_ROW"
to od-severity-header-n-above-entries       sev-header-high            2 ""
OD_5929_ROW="cr-od-1e4023a16c49${TAB}sug${TAB}scripts/handover/chief-kit/chief-duty-sweep.sh${TAB}351-354${TAB}Read the dispatcher copy's content and mtime from one open file."
to od-additional-unverified-pr5929-one-row  add-unv                    0 "$OD_5929_ROW"
to od-additional-verified-stray-severity-blocks add-unv-stray-verified 2 ""
to od-unverified-in-minor-keeps-title-and-id add-unv-in-minor          0 "$OD_5929_ROW"
OD_SEP_ROWS=$(sed "s/~/$TAB/g" <<'SEP_ROWS_EOF'
cr-od-0965c327c1ec~sug~scripts/station-ops/test-bypass-launchd.sh~1331-1331~Assert which Bun executable the sender runs.
cr-od-2f69dec5ab09~sug~scripts/station-ops/test-bypass-launchd.sh~1244-1244~Build the injected marker path from the fixture that the case uses.
cr-od-dc4641735b93~sug~scripts/station-ops/test-bypass-launchd.sh~1283-1283~Keep the managed-home test off the operator's real access file.
cr-od-27ddf6873200~sug~docs/internals/bypass-launch-route.md~280-280~Document when `restart` refuses.
cr-od-ec8b4d10b13f~sug~docs/internals/bypass-launch-route.md~297-300~Distinguish the update commands on Linux and macOS.
cr-od-0b955ed14a76~sug~docs/internals/bypass-launch-route.md~290-290~Describe the restart limits operators will encounter.
cr-od-f75b9bfa3c02~sug~scripts/station-ops/test-bypass-service.sh~157-157~Require the second `on` to succeed before checking that it did not restart.
cr-od-c35d94565f09~sug~scripts/station-ops/test-bypass-service.sh~85-85~Check the render command's exit status as well as its output.
cr-od-ec4180f7ddec~sug~scripts/station-ops/test-bypass-service.sh~34-43~Make the manager stubs reject the wrong target.
cr-od-0a7bf7a8544e~sug~scripts/station-ops/bypass-service.sh~51-51~XML-escape `HOME` when rendering the LaunchAgent.
cr-od-890f3d48368a~sug~scripts/station-ops/bypass-service.sh~111-111~Stop activation when the bucket configuration is not saved.
cr-od-211544b1f1f4~sug~scripts/station-ops/bypass-service.sh~135-135~Make macOS `off` persist across login.
cr-od-7052b79716b4~sug~scripts/station-ops/bypass-service.sh~179-179~Do not start a macOS job that has exited during the restart check.
cr-od-f77a265ee9d6~sug~scripts/station-ops/bypass-launchd.sh~449-452~Check recovery renames before reporting success.
cr-od-578a94329afa~sug~scripts/station-ops/bypass-launchd.sh~193-193~Add a kill-after interval to the bounded service calls.
cr-od-a655cd276586~sug~scripts/station-ops/bypass-launchd.sh~474-474~Stop the launch when the grant marker is not written.
cr-od-5dcf4f39e1d1~sug~scripts/himmelctl/test/test-himmelctl-bypass.sh~19-19~Preserve argument boundaries in the service stub.
cr-od-e6688d2e0818~sug~scripts/test-himmel-update-chain.sh~517-521~Assert the exit code for both failure cases.
cr-od-ce5bbb1cf90a~sug~scripts/test-himmel-update-chain.sh~485-487~Validate the complete service invocation.
cr-od-eb0186f3cd10~sug~scripts/station-ops/units/com.himmel.bypass-launchd.plist~39-40~Relaunch loop on duplicate owner: launchd cannot exclude exit 3 by status.
SEP_ROWS_EOF
)
to od-severity-minor-separators-list-20     sev-sep                    0 "$OD_SEP_ROWS"
to od-severity-minor-separators-header-n-above-entries sev-sep-header-high 2 ""
to od-severity-unknown-section-drifts       sev-unknown-section        2 ""
to od-followup-comments-layout              od-followup                0 "$OD_FOLLOWUP_ROW"
to od-followup-header-without-finding       od-followup-header-only    2 ""
to od-followup-badge-without-fields         od-followup-badge-only     2 ""
to od-followup-unknown-badge-drifts         od-followup-other-badge    2 ""
to od-followup-missing-link-not-borrowed    od-followup-no-link        2 ""
t followup-comments-counted                 od-followup                0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t followup-header-without-finding-blocks    od-followup-header-only    2
t followup-unknown-badge-blocks             od-followup-other-badge    2
t followup-prior-head-counted               od-followup-prior          0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
t followup-prior-drift-not-clean            od-followup-other-badge-prior 0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
to od-followup-nitpick-only-no-rows         fu-nitpick                 0 ""
to od-followup-mixed-keeps-outside-row      fu-mixed                   0 "$OD_FOLLOWUP_ROW"
to od-followup-nitpick-unknown-badge-drifts fu-nitpick-other-badge     2 ""
t followup-nitpick-only-counted             fu-nitpick                 0 "outside=0 nitpick=1 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t followup-nitpick-prior-not-outside        fu-nitpick-prior           0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=0 substantive=0"
t followup-mixed-outside-still-counted      fu-mixed                   0 "outside=1 nitpick=1 additional=0 prior_outside=0 markers=2 head_reviews=1 substantive=1"
t followup-mixed-prior-outside-counted      fu-mixed-prior             0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
t followup-nitpick-unknown-badge-blocks     fu-nitpick-other-badge     2
t followup-nitpick-unknown-badge-prior-drift fu-nitpick-other-badge-prior 0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
FU_PRIOR1="outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
t  followup-unk-beside-known-blocks         fu-unk-beside-known        2
to od-followup-unk-beside-known-drifts      fu-unk-beside-known        2 ""
t  followup-unk-beside-known-prior-drift    fu-unk-beside-known-prior  0 "$FU_PRIOR1"
t  followup-picture-badge-beside-nit-blocks fu-pic-beside-nit          2
to od-followup-picture-beside-nit-drifts    fu-pic-beside-nit          2 ""
t  followup-picture-badge-prior-drift       fu-pic-beside-nit-prior    0 "$FU_PRIOR1"
t  followup-plain-summary-beside-nit-blocks fu-plain-beside-nit        2
to od-followup-plain-beside-nit-drifts      fu-plain-beside-nit        2 ""
t  followup-plain-summary-prior-drift       fu-plain-beside-nit-prior  0 "$FU_PRIOR1"
to od-followup-malformed-od-beside-nit      fu-od-malformed-nit        2 ""
to od-followup-nit-after-incomplete-od      fu-nit-after-incomplete    2 ""
to od-followup-nit-between-two-od           fu-sandwich                0 "$OD_FOLLOWUP_ROW
$OD_FOLLOWUP_ROW"
t  followup-nit-between-two-od-counted      fu-sandwich                0 "outside=2 nitpick=1 additional=0 prior_outside=0 markers=3 head_reviews=1 substantive=1"
t  followup-legacy-unparse-plus-nit-blocks  fu-legacy-unparse-nit      2
t  followup-legacy-unparse-plus-nit-prior   fu-legacy-unparse-nit-prior 0 "$FU_PRIOR1"
t  legacy-unparse-prior-without-header-as-before fu-legacy-bare-prior  0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=0 substantive=0"
t  followup-header-variant-nit-unk-blocks   fu-hdr-variant             2
t  followup-nit-legacy-unk-blocks           fu-nit-legacy-unk          2
to od-followup-nit-legacy-unk-drifts        fu-nit-legacy-unk          2 ""
t  followup-nit-legacy-unk-prior-drift      fu-nit-legacy-unk-prior    0 "$FU_PRIOR1"
t  followup-od-legacy-unk-blocks            fu-od-legacy-unk           2
to od-followup-od-legacy-unk-drifts         fu-od-legacy-unk           2 ""
t  followup-plain-title-legacy-blocks       fu-plain-title-legacy      2
to od-followup-plain-title-legacy-drifts    fu-plain-title-legacy      2 ""
t  followup-plain-title-legacy-prior-drift  fu-plain-title-legacy-prior 0 "$FU_PRIOR1"
# The recorder reads a PRIOR head through cr_body_outside_findings: drift there
# must be rc 2, not zero rows.
top od-prior-followup-nitpick-only-no-rows  fu-nitpick-prior           0 ""
top od-prior-unk-beside-known-drifts        fu-unk-beside-known-prior  2 ""
top od-prior-picture-beside-nit-drifts      fu-pic-beside-nit-prior    2 ""
top od-prior-plain-beside-nit-drifts        fu-plain-beside-nit-prior  2 ""
top od-prior-legacy-unparse-nit-drifts      fu-legacy-unparse-nit-prior 2 ""
top od-prior-nit-legacy-unk-drifts          fu-nit-legacy-unk-prior    2 ""
top od-prior-plain-title-legacy-drifts      fu-plain-title-legacy-prior 2 ""
top ph-additional-unverified-prior-head-one-row add-unv-prior          0 "$OD_5929_ROW"
t  followup-nit-alt-in-title-blocks        fu-nit-in-title            2
t  followup-nit-alt-in-title-prior-drift    fu-nit-in-title-prior      0 "$FU_PRIOR1"
to od-infra-error-rc1         error             1 ""
# cr_body_findings itself: the header variant "Outside the diff (N)" is now
# COUNTED (before, outside read 0 and only the markers canary caught it).
t the-diff-header-counted      od-range          0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
t legacy-layout-still-counts-2 od-legacy         0 "outside=2 nitpick=0 additional=0 prior_outside=0 markers=2 head_reviews=1 substantive=1"

# ── prior-head outside-diff reader ──────────────────────────────
# cr_body_prior_outside_heads lists, one commit_id per line (oldest review
# first), EVERY prior head (commit_id != head) whose LATEST SUBSTANTIVE bot
# review carries an outside-diff count — the heads the prior-head disposition
# gate must key each finding to. Same selector rule as the at-head reader.
BQ_BODY=$(cat "$OD_BQ"); RANGE_BODY=$(cat "$OD_RANGE")
# mk_prior_reviews <out> <uid> <commit1> <ts1> <id1> <body1> [<commit2> <ts2> <id2> <body2>]...
mk_prior_reviews() {
    local out="$1" uid="$2"; shift 2
    local arr='[]' c ts id b
    while [ "$#" -ge 4 ]; do
        c="$1"; ts="$2"; id="$3"; b="$4"; shift 4
        arr=$(jq -c --argjson uid "$uid" --arg c "$c" --arg ts "$ts" --argjson id "$id" --arg b "$b" \
            '. + [{user:{id:$uid,login:"coderabbitai[bot]"},commit_id:$c,submitted_at:$ts,id:$id,body:$b}]' <<<"$arr")
    done
    printf '%s' "$arr" > "$out"
}
mk_prior_reviews "$RESP_DIR/ph-two-heads.json" "$UID_OK" \
    shaA 2024-01-01T00:00:00Z 4001 "$BQ_BODY" \
    shaB 2024-01-01T00:00:10Z 4002 "$RANGE_BODY" \
    "$HEAD" 2024-01-01T00:00:20Z 4003 "$CLEAN_BODY"
# Same list, newest-first in the payload: order comes from submitted_at.
mk_prior_reviews "$RESP_DIR/ph-two-heads-reversed.json" "$UID_OK" \
    shaB 2024-01-01T00:00:10Z 4002 "$RANGE_BODY" \
    shaA 2024-01-01T00:00:00Z 4001 "$BQ_BODY"
mk_prior_reviews "$RESP_DIR/ph-later-head-clean.json" "$UID_OK" \
    shaA 2024-01-01T00:00:00Z 4011 "$BQ_BODY" \
    shaB 2024-01-01T00:00:10Z 4012 "$CLEAN_BODY"
mk_prior_reviews "$RESP_DIR/ph-superseded-at-same-head.json" "$UID_OK" \
    shaA 2024-01-01T00:00:00Z 4021 "$BQ_BODY" \
    shaA 2024-01-01T00:00:10Z 4022 "$CLEAN_BODY"
mk_prior_reviews "$RESP_DIR/ph-empty-later-keeps.json" "$UID_OK" \
    shaA 2024-01-01T00:00:00Z 4031 "$BQ_BODY" \
    shaA 2024-01-01T00:00:10Z 4032 ""
mk_prior_reviews "$RESP_DIR/ph-head-only.json" "$UID_OK" \
    "$HEAD" 2024-01-01T00:00:00Z 4041 "$BQ_BODY"
mk_prior_reviews "$RESP_DIR/ph-wrong-id.json" "$UID_WRONG" \
    shaA 2024-01-01T00:00:00Z 4051 "$BQ_BODY"
mk_prior_reviews "$RESP_DIR/ph-followup-drift.json" "$UID_OK" \
    shaA 2024-01-01T00:00:00Z 4061 "$(cat "$TMP/od-followup-other-badge.txt")"

# tp <name> <GH_STUB_MODE> <expected-rc> <expected-stdout>
tp() {
    local name="$1" mode="$2" want="$3" want_out="$4" rc=0 out
    export GH_STUB_MODE="$mode"
    export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
    out=$(cr_body_prior_outside_heads o r 42 "$HEAD" 2>"$TMP/err-$name") || rc=$?
    if [ "$rc" != "$want" ]; then
        fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want) out='$out'"
        sed 's/^/  err: /' "$TMP/err-$name"
        return
    fi
    if [ "$out" != "$want_out" ]; then
        fail=$((fail+1)); echo "FAIL $name (stdout mismatch)"
        echo "  got:  $(printf '%s' "$out" | tr '\n' '|')"
        echo "  want: $(printf '%s' "$want_out" | tr '\n' '|')"
        return
    fi
    pass=$((pass+1)); echo "ok   $name"
}
tp ph-two-prior-heads-listed-oldest-first   ph-two-heads               0 "shaA
shaB"
tp ph-order-from-submitted-at-not-payload   ph-two-heads-reversed      0 "shaA
shaB"
tp ph-clean-later-head-omitted              ph-later-head-clean        0 "shaA"
tp ph-superseded-at-same-head-omitted       ph-superseded-at-same-head 0 ""
tp ph-empty-later-review-keeps-head         ph-empty-later-keeps       0 "shaA"
tp ph-current-head-is-not-prior             ph-head-only               0 ""
tp ph-wrong-user-id-no-heads                ph-wrong-id                0 ""
tp ph-followup-drift-head-kept              ph-followup-drift          0 "shaA"
tp ph-followup-nitpick-only-omitted         fu-nitpick-prior           0 ""
tp ph-followup-mixed-keeps-head             fu-mixed-prior             0 "oldsha1"
tp ph-followup-nitpick-unknown-badge-kept   fu-nitpick-other-badge-prior 0 "oldsha1"
tp ph-followup-unk-beside-known-kept        fu-unk-beside-known-prior  0 "oldsha1"
tp ph-followup-picture-beside-nit-kept      fu-pic-beside-nit-prior    0 "oldsha1"
tp ph-followup-plain-beside-nit-kept        fu-plain-beside-nit-prior  0 "oldsha1"
tp ph-followup-legacy-unparse-nit-kept      fu-legacy-unparse-nit-prior 0 "oldsha1"
tp ph-legacy-unparse-no-header-omitted      fu-legacy-bare-prior       0 ""
tp ph-followup-nit-alt-in-title-kept        fu-nit-in-title-prior      0 "oldsha1"
tp ph-followup-nit-legacy-unk-kept          fu-nit-legacy-unk-prior    0 "oldsha1"
tp ph-followup-plain-title-legacy-kept      fu-plain-title-legacy-prior 0 "oldsha1"
tp ph-infra-error-rc1                     error                      1 ""
tp ph-additional-unverified-prior-head-listed add-unv-prior            0 "oldsha1"

afl_head() { printf '%s\n' '<!-- coderabbit-ai-generated:v1 -->' '' '<!-- actionable-findings-layout:v1 -->' '' '## Actionable comments' ''; }

{ afl_head; cat <<'AFL_INLINE_EOF'; } > "$TMP/afl-inline-arch.body.txt" || exit 1
<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /><img width="72" height="16" alt="Minor" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /></picture></sub> 2</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:e1129aedb10bf5de0a0623ec44ffe02fe8f88d34a593f4538bc17189b90b11ba --><a href="https://github.com/example-org/repo/blob/ede8a9e99ea8f1ae870ff82c3623faa84855bbce/scripts/lib/staged-net-diff.sh#L46-L46">Preserve valid Git pathnames in merge diffs.</a></li>
<li><!-- actionable-architecture-row:start --><div>The local leak gate no longer checks all content newly introduced relative to HEAD in a merge.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial.svg" /><img width="72" height="16" alt="Trivial" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial.svg" /></picture></sub> 2</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:c1b297c47664711a33f9bd60013d1fb0d728c1f0d4703e0fcda9e2187767ae65 --><a href="https://github.com/example-org/repo/blob/ede8a9e99ea8f1ae870ff82c3623faa84855bbce/scripts/hooks/test-check-lockfile-integrity.sh#L466-L466">Make the npm stub validate the required command.</a></li>
<li><!-- actionable-architecture-row:start --><div>The npm audit now runs on manifest or lockfile changes during local pre-push.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

---

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix all issues</summary>
<dl>
<dd>

```
Inline comments:
Review comments at @scripts/lib/staged-net-diff.sh:
- Line 46: Preserve valid Git pathnames in merge diffs.
```

</dd>
</dl>
</details>

<h6>
<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/info.svg" width="12" height="12" align="absmiddle" alt=""></picture> Review info</summary>
<dl><dd>Repository: example-org/repo · Branch: refactor/proj-101-sample</dd></dl>
</details>
</h6>
AFL_INLINE_EOF

{ afl_head; cat <<'AFL_NIT_EOF'; } > "$TMP/afl-nit-nested.body.txt" || exit 1
<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /><img width="72" height="16" alt="Minor" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /></picture></sub> 3</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:915f630ce8c39a98d23013dddc9d615e55ccd9194b17a91edb58a4cb7d89fe91 --><a href="https://github.com/example-org/repo/blob/48ff6211b6681bad5d8b868dbce686b9ffb62c0a/scripts/lint/test-check-test-honesty.sh#L350-L350">Compare the complete surface after marker deletion.</a></li>
<li><!-- actionable-architecture-row:start --><div>The local leak gate omits staged paths identical to a merge parent.</div><!-- actionable-architecture-row:end --></li>
<li><!-- actionable-architecture-row:start --><div>The npm audit, license, and signature hooks move to manifest and lockfile triggers.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/nitpick-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/nitpick.svg" /><img width="72" height="16" alt="Nitpick" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/nitpick.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Test 24o cannot detect loss of the parent-baseline check.</strong></div>
<div><code>scripts/lint/test-shell-lint.sh</code>, lines <code>1798–1799</code> · <strong>Maintainability &amp; Code Quality</strong> · <strong>Quick win</strong></div>
<div>Test 24o asserts only exit 0. These mutations would still pass it:</div>
<ul>
<li>Remove the <code>MERGE_HEAD</code> parent loop in <code>_baseline_growth</code>.</li>
<li>Skip <code>_baseline_growth</code> for staged merges.</li>
</ul>
<div>The parent-baseline path that this PR adds has no failing case.</div>
<details>
<summary>Proposed addition after line 1799</summary><pre><code class="language-diff">+(cd &quot;$GR5&quot; &amp;&amp; printf &apos;scripts/p2-0001.sh\tshellcheck\t2\treason-0001\n&apos; &gt;&gt; &quot;$GRB&quot; &amp;&amp; git add &quot;$GRB&quot;) &gt;/dev/null 2&gt;&amp;1 || exit 1
</code></pre>
</details>

<!-- ai-agent-prompt:start -->

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix issue</summary>
<dl>
<dd>

```
Review comment at @scripts/lint/test-shell-lint.sh around lines 1798 - 1799:
Add a staged baseline row for scripts/p2-0001.sh at count 2 reusing reason-0001.
```

</dd>
</dl>
</details>

<!-- ai-agent-prompt:end -->

<!-- cr-comment:v1:b4f916ec61629a6435000318 --></li>
</ol>
</dd></dl>
</details>

---

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix all issues</summary>
<dl>
<dd>

```
Nitpick comments:
Review comments at @scripts/lint/test-shell-lint.sh:
- Around line 1798-1799: Add a staged baseline row for scripts/p2-0001.sh.
```

</dd>
</dl>
</details>

<h6>
<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/info.svg" width="12" height="12" align="absmiddle" alt=""></picture> Review info</summary>
<dl><dd>Repository: example-org/repo · Branch: refactor/proj-101-sample</dd></dl>
</details>
</h6>
AFL_NIT_EOF

{ afl_head; cat <<'AFL_MINOR_EOF'; } > "$TMP/afl-minor-body.body.txt" || exit 1
<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /><img width="72" height="16" alt="Minor" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Inherited baseline counts from a renamed merge-parent path are flagged as growth.</strong></div>
<div><code>scripts/lint/shell-lint.sh</code>, lines <code>240</code> · <strong>Functional Correctness</strong> · <strong>Poor tradeoff</strong></div>
<div>In a merge, a destination path that already exists in HEAD&apos;s baseline keeps HEAD&apos;s count as its prior value.</div>
<div>The correction must treat a parent&apos;s count under the renamed-from path as a valid prior count for the destination.</div>

<!-- ai-agent-prompt:start -->

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix issue</summary>
<dl>
<dd>

```
Review comment at @scripts/lint/shell-lint.sh at line 240:
Update the staged merge baseline comparison in shell-lint.sh.
```

</dd>
</dl>
</details>

<!-- ai-agent-prompt:end -->

<!-- cr-comment:v1:0d7150b46f17b8be9bf64bcc --></li>
</ol>
</dd></dl>
</details>

---

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix all issues</summary>
<dl>
<dd>

```
Minor comments:
Review comments at @scripts/lint/shell-lint.sh:
- Line 240: Update the staged merge baseline comparison in shell-lint.sh.
```

</dd>
</dl>
</details>

<h6>
<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/info.svg" width="12" height="12" align="absmiddle" alt=""></picture> Review info</summary>
<dl><dd>Repository: example-org/repo · Branch: refactor/proj-101-sample</dd></dl>
</details>
</h6>
AFL_MINOR_EOF

{ afl_head; cat <<'AFL_CMT_EOF'; } > "$TMP/afl-crit-major-triv.body.txt" || exit 1
<details>
<summary><sub><picture><img width="72" height="16" alt="Critical" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/critical.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Don&apos;t skip parent&#39;s RED -&gt; GREEN &amp; merge checks.</strong></div>
<div><code>scripts/lint/test-shell-lint.sh</code>, lines <code>1798–1799</code> · <strong>Security</strong></div>
<div>Ensure both bounds run.</div>
<!-- cr-comment:v1:aa11bb22cc33dd44ee55ff66 --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><img width="72" height="16" alt="Major" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/major.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Add <code>scripts/lib/worktree-inuse.sh</code> to the trust-path list.</strong></div>
<div><code>scripts/ci/ci-trust-paths.txt</code>, line <code>37</code> · <strong>Security</strong></div>
<div>Add the trust-path pattern.</div>
<!-- cr-comment:v1:11223344556677889900aabb --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><img width="72" height="16" alt="Trivial" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Make the npm stub validate &quot;ci --dry-run&quot; &lt;args&gt;.</strong></div>
<div><code>scripts/hooks/test-check-lockfile-integrity.sh</code>, lines <code>466</code> · <strong>Maintainability</strong></div>
<div>Check arguments before exiting.</div>
<!-- cr-comment:v1:ccddeeff0011223344556677 --></li>
</ol>
</dd></dl>
</details>

---
AFL_CMT_EOF

mk_json_from_file "$RESP_DIR/afl-inline-arch.json"      "$UID_OK" "$HEAD" "$TMP/afl-inline-arch.body.txt"
mk_json_from_file "$RESP_DIR/afl-nit-nested.json"       "$UID_OK" "$HEAD" "$TMP/afl-nit-nested.body.txt"
mk_json_from_file "$RESP_DIR/afl-nit-nested-prior.json" "$UID_OK" "oldsha1" "$TMP/afl-nit-nested.body.txt"
mk_json_from_file "$RESP_DIR/afl-minor-body.json"       "$UID_OK" "$HEAD" "$TMP/afl-minor-body.body.txt"
mk_json_from_file "$RESP_DIR/afl-minor-body-prior.json" "$UID_OK" "oldsha1" "$TMP/afl-minor-body.body.txt"
mk_json_from_file "$RESP_DIR/afl-crit-major-triv.json"  "$UID_OK" "$HEAD" "$TMP/afl-crit-major-triv.body.txt"

sed 's/<\/picture><\/sub> 2<\/summary>/<\/picture><\/sub> 3<\/summary>/' "$TMP/afl-inline-arch.body.txt" > "$TMP/afl-hdr-mismatch.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-hdr-mismatch.json" "$UID_OK" "$HEAD" "$TMP/afl-hdr-mismatch.body.txt"

sed -e '/alt="Minor"/s/<\/picture><\/sub> 2<\/summary>/<\/picture><\/sub> 3<\/summary>/' \
    -e '/alt="Trivial"/s/<\/picture><\/sub> 2<\/summary>/<\/picture><\/sub> 1<\/summary>/' \
    "$TMP/afl-inline-arch.body.txt" > "$TMP/afl-hdr-cross-cancel.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-hdr-cross-cancel.json" "$UID_OK" "$HEAD" "$TMP/afl-hdr-cross-cancel.body.txt"

sed 's/alt="Minor"/alt="Blocker"/' "$TMP/afl-inline-arch.body.txt" > "$TMP/afl-unknown-badge.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-unknown-badge.json"       "$UID_OK" "$HEAD" "$TMP/afl-unknown-badge.body.txt"
mk_json_from_file "$RESP_DIR/afl-unknown-badge-prior.json" "$UID_OK" "oldsha1" "$TMP/afl-unknown-badge.body.txt"

sed 's/alt="Minor"/alt="Blocker"/' "$TMP/afl-nit-nested.body.txt" > "$TMP/afl-unknown-beside-nit.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-unknown-beside-nit.json" "$UID_OK" "$HEAD" "$TMP/afl-unknown-beside-nit.body.txt"

mk_json_from_str "$RESP_DIR/afl-layout-marker-only.json" "$UID_OK" "$HEAD" "<!-- actionable-findings-layout:v1 -->"

sed '/cr-comment:v1:0d7150b46f17b8be9bf64bcc/r '"$TMP/add-unv-extra-marker.txt" "$TMP/afl-minor-body.body.txt" > "$TMP/afl-extra-marker.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-extra-marker.json" "$UID_OK" "$HEAD" "$TMP/afl-extra-marker.body.txt"

grep -v 'scripts/lint/shell-lint.sh.*lines.*240' "$TMP/afl-minor-body.body.txt" > "$TMP/afl-missing-loc.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-missing-loc.json" "$UID_OK" "$HEAD" "$TMP/afl-missing-loc.body.txt"

grep -v 'actionable-findings-layout:v1' "$TMP/afl-minor-body.body.txt" > "$TMP/afl-heading-only.body.txt" || exit 1
mk_json_from_file "$RESP_DIR/afl-heading-only.json" "$UID_OK" "$HEAD" "$TMP/afl-heading-only.body.txt"

{ afl_head; cat <<'AFL_OD_EOF'; } > "$TMP/afl-outside-diff.body.txt" || exit 1
<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/major-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/major.svg" /><img width="72" height="16" alt="Major" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/major.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:ee4f09976c2f765a0aea1ce5d654ed737d7150905e82dde8632a50f6bd5a5f6a --><a href="https://github.com/acme-org/Demo/blob/2523ea2ab6f1b16303853f5ba8a8ba60709c9a13/scripts/foo.sh#L50-L54">Verify the signed verdict against the target branch.</a></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /><img width="72" height="16" alt="Minor" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/minor.svg" /></picture></sub> 2</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:31e89d7e9b7b3e82c323347b816a3e602a2454386190b6e34737ad8b73a98aaf --><a href="https://github.com/acme-org/Demo/blob/2523ea2ab6f1b16303853f5ba8a8ba60709c9a13/scripts/bar.sh#L24-L26">Validate the complete first-line route.</a></li>
<li><!-- actionable-architecture-row:start --><div>The readiness consumer can accept a verdict without consulting the head-level veto.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial.svg" /><img width="72" height="16" alt="Trivial" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/trivial.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-architecture-row:start --><div>A reaper running during transition can remove the working copy before completion.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

<details>
<summary><sub><picture><source media="(prefers-color-scheme: dark)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff-dark.svg" /><source media="(prefers-color-scheme: light)" srcset="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff.svg" /><img width="107" height="16" alt="Outside diff" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff.svg" /></picture></sub> 2</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Show the recovery path when primary lane is closed.</strong></div>
<div><code>scripts/foo.sh</code>, lines <code>3624</code> · <strong>Functional Correctness</strong> · <strong>Quick win</strong></div>
<div>Keep the normal instructions and point to the fallback procedure when bank status permits it.</div>

<!-- ai-agent-prompt:start -->

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix issue</summary>
<dl>
<dd>

```
Review comment at @scripts/foo.sh at line 3624:
Update the operator guidance in the recovery message.
```

</dd>
</dl>
</details>

<!-- ai-agent-prompt:end -->

<!-- cr-comment:v1:6c870dfed90c38c18e017227 --></li>
<li><div><strong>Show the cross-family invocation in usage.</strong></div>
<div><code>scripts/bar.sh</code>, lines <code>145–150</code> · <strong>Functional Correctness</strong> · <strong>Quick win</strong></div>
<div>Add the cross-family form with its required arguments.</div>

<!-- ai-agent-prompt:start -->

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix issue</summary>
<dl>
<dd>

```
Review comment at @scripts/bar.sh around lines 145-150:
Update the usage output in bar.sh.
```

</dd>
</dl>
</details>

<!-- ai-agent-prompt:end -->

<!-- cr-comment:v1:5faf0a7fb4587df2c8be73ee --></li>
</ol>
</dd></dl>
</details>

---

<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/bot.svg" width="16" height="16" align="absmiddle" alt=""></picture> Prompt to fix all issues</summary>
<dl>
<dd>

```
Outside diff comments:
Review comments at @scripts/bar.sh:
- Lines 145-150: Show the cross-family invocation in usage.
```

</dd>
</dl>
</details>

<h6>
<details>
<summary><picture><img src="https://storage.googleapis.com/coderabbit_public_assets/review-comment-icons-v1/info.svg" width="12" height="12" align="absmiddle" alt=""></picture> Review info</summary>
<dl><dd>Repository: acme-org/Demo · Branch: feat/sample-branch</dd></dl>
</details>
</h6>
AFL_OD_EOF

{ afl_head; cat <<'AFL_OD_INLINE_EOF'; } > "$TMP/afl-od-inline.body.txt" || exit 1
<details>
<summary><sub><picture><img width="107" height="16" alt="Outside diff" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-inline:ee4f09976c2f765a0aea1ce5d654ed737d7150905e82dde8632a50f6bd5a5f6a --><a href="https://github.com/acme-org/Demo/blob/2523ea2ab6f1b16303853f5ba8a8ba60709c9a13/scripts/foo.sh#L50-L54">Unexpected inline item inside Outside diff section.</a></li>
</ol>
</dd></dl>
</details>

---
AFL_OD_INLINE_EOF

{ afl_head; cat <<'AFL_OD_ARCH_EOF'; } > "$TMP/afl-od-arch.body.txt" || exit 1
<details>
<summary><sub><picture><img width="107" height="16" alt="Outside diff" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff.svg" /></picture></sub> 1</summary>
<br>

<dl><dd>
<ol>
<li><!-- actionable-architecture-row:start --><div>Unexpected architecture row inside Outside diff section.</div><!-- actionable-architecture-row:end --></li>
</ol>
</dd></dl>
</details>

---
AFL_OD_ARCH_EOF

{ afl_head; cat <<'AFL_OD_MIXED_INLINE_EOF'; } > "$TMP/afl-od-mixed-inline.body.txt" || exit 1
<details>
<summary><sub><picture><img width="107" height="16" alt="Outside diff" src="https://storage.googleapis.com/coderabbit_public_assets/review-finding-badges-v1/no-dot-v2/outside-diff.svg" /></picture></sub> 2</summary>
<br>

<dl><dd>
<ol>
<li><div><strong>Show the recovery path when primary lane is closed.</strong></div>
<div><code>scripts/foo.sh</code>, lines <code>3624</code> · <strong>Functional Correctness</strong></div>
<div>Keep the normal instructions.</div>
<!-- cr-comment:v1:6c870dfed90c38c18e017227 --></li>
<li><!-- actionable-inline:ee4f09976c2f765a0aea1ce5d654ed737d7150905e82dde8632a50f6bd5a5f6a --><a href="https://github.com/acme-org/Demo/blob/2523ea2ab6f1b16303853f5ba8a8ba60709c9a13/scripts/foo.sh#L50-L54">Unexpected inline item beside body item.</a></li>
</ol>
</dd></dl>
</details>

---
AFL_OD_MIXED_INLINE_EOF

mk_json_from_file "$RESP_DIR/afl-outside-diff.json"       "$UID_OK" "$HEAD" "$TMP/afl-outside-diff.body.txt"
mk_json_from_file "$RESP_DIR/afl-outside-diff-prior.json" "$UID_OK" "oldsha1" "$TMP/afl-outside-diff.body.txt"
mk_json_from_file "$RESP_DIR/afl-od-inline.json"          "$UID_OK" "$HEAD" "$TMP/afl-od-inline.body.txt"
mk_json_from_file "$RESP_DIR/afl-od-inline-prior.json"    "$UID_OK" "oldsha1" "$TMP/afl-od-inline.body.txt"
mk_json_from_file "$RESP_DIR/afl-od-arch.json"            "$UID_OK" "$HEAD" "$TMP/afl-od-arch.body.txt"
mk_json_from_file "$RESP_DIR/afl-od-mixed-inline.json"    "$UID_OK" "$HEAD" "$TMP/afl-od-mixed-inline.body.txt"

AFL_MINOR_ROW="cr-od-64e21ae93398${TAB}sug${TAB}scripts/lint/shell-lint.sh${TAB}240${TAB}Inherited baseline counts from a renamed merge-parent path are flagged as growth."
AFL_CMT_ROWS="cr-od-353e4cde6afd${TAB}crit${TAB}scripts/lint/test-shell-lint.sh${TAB}1798-1799${TAB}Don't skip parent's RED -> GREEN & merge checks.
cr-od-48c6b2255624${TAB}imp${TAB}scripts/ci/ci-trust-paths.txt${TAB}37${TAB}Add scripts/lib/worktree-inuse.sh to the trust-path list.
cr-od-d8cd2f24811e${TAB}sug${TAB}scripts/hooks/test-check-lockfile-integrity.sh${TAB}466${TAB}Make the npm stub validate \"ci --dry-run\" <args>."
AFL_OD_ROWS="cr-od-f325b0fb4761${TAB}imp${TAB}scripts/foo.sh${TAB}3624${TAB}Show the recovery path when primary lane is closed.
cr-od-06b0945b2ec3${TAB}imp${TAB}scripts/bar.sh${TAB}145-150${TAB}Show the cross-family invocation in usage."

t  afl-inline-and-arch-only-all-zero        afl-inline-arch            0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=1 substantive=1"
to od-afl-inline-and-arch-only-no-rows      afl-inline-arch            0 ""
t  afl-nitpick-with-nested-ul-counted       afl-nit-nested             0 "outside=0 nitpick=1 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
to od-afl-nitpick-with-nested-ul-no-rows    afl-nit-nested             0 ""
t  afl-minor-body-finding-counted           afl-minor-body             0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
to od-afl-minor-body-finding-row            afl-minor-body             0 "$AFL_MINOR_ROW"
t  afl-heading-only-detection-counted       afl-heading-only           0 "outside=1 nitpick=0 additional=0 prior_outside=0 markers=1 head_reviews=1 substantive=1"
to od-afl-heading-only-detection-row        afl-heading-only           0 "$AFL_MINOR_ROW"
t  afl-crit-major-trivial-and-endash-counts afl-crit-major-triv        0 "outside=3 nitpick=0 additional=0 prior_outside=0 markers=3 head_reviews=1 substantive=1"
to od-afl-crit-major-trivial-and-endash     afl-crit-major-triv        0 "$AFL_CMT_ROWS"
t  afl-outside-diff-badge-counted           afl-outside-diff           0 "outside=2 nitpick=0 additional=0 prior_outside=0 markers=2 head_reviews=1 substantive=1"
to od-afl-outside-diff-badge-rows           afl-outside-diff           0 "$AFL_OD_ROWS"
t  afl-outside-diff-inline-item-blocks      afl-od-inline              2
to od-afl-outside-diff-inline-item-drifts   afl-od-inline              2 ""
t  afl-outside-diff-arch-item-blocks        afl-od-arch                2
to od-afl-outside-diff-arch-item-drifts     afl-od-arch                2 ""
t  afl-outside-diff-mixed-inline-blocks     afl-od-mixed-inline        2
to od-afl-outside-diff-mixed-inline-drifts  afl-od-mixed-inline        2 ""
t  afl-section-header-count-mismatch-blocks afl-hdr-mismatch           2
to od-afl-section-header-count-mismatch     afl-hdr-mismatch           2 ""
t  afl-cross-section-count-offset-blocks    afl-hdr-cross-cancel       2
to od-afl-cross-section-count-offset        afl-hdr-cross-cancel       2 ""
t  afl-unknown-badge-blocks                 afl-unknown-badge          2
to od-afl-unknown-badge-drifts              afl-unknown-badge          2 ""
t  afl-unknown-badge-beside-nitpick-blocks  afl-unknown-beside-nit     2
to od-afl-unknown-badge-beside-nitpick      afl-unknown-beside-nit     2 ""
t  afl-zero-sections-blocks                 afl-layout-marker-only     2
to od-afl-zero-sections-drifts              afl-layout-marker-only     2 ""
t  afl-extra-marker-blocks                  afl-extra-marker           2
to od-afl-extra-marker-drifts               afl-extra-marker           2 ""
t  afl-missing-location-line-blocks         afl-missing-loc            2
to od-afl-missing-location-line-drifts      afl-missing-loc            2 ""
t  afl-prior-head-outside-counted           afl-minor-body-prior       0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
tp ph-afl-prior-head-outside-listed         afl-minor-body-prior       0 "oldsha1"
top od-prior-afl-minor-body-row             afl-minor-body-prior       0 "$AFL_MINOR_ROW"
t  afl-prior-head-outside-diff-counted      afl-outside-diff-prior     0 "outside=0 nitpick=0 additional=0 prior_outside=2 markers=0 head_reviews=0 substantive=0"
tp ph-afl-prior-head-outside-diff-listed    afl-outside-diff-prior     0 "oldsha1"
top od-prior-afl-outside-diff-rows          afl-outside-diff-prior     0 "$AFL_OD_ROWS"
t  afl-prior-head-od-inline-drift-counted   afl-od-inline-prior        0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
tp ph-afl-prior-head-od-inline-drift-listed afl-od-inline-prior        0 "oldsha1"
top od-prior-afl-od-inline-drifts           afl-od-inline-prior        2 ""
t  afl-prior-head-nitpick-not-outside       afl-nit-nested-prior       0 "outside=0 nitpick=0 additional=0 prior_outside=0 markers=0 head_reviews=0 substantive=0"
tp ph-afl-prior-head-nitpick-omitted        afl-nit-nested-prior       0 ""
top od-prior-afl-nitpick-no-rows            afl-nit-nested-prior       0 ""
t  afl-prior-head-drift-counted             afl-unknown-badge-prior    0 "outside=0 nitpick=0 additional=0 prior_outside=1 markers=0 head_reviews=0 substantive=0"
tp ph-afl-prior-head-drift-listed           afl-unknown-badge-prior    0 "oldsha1"
top od-prior-afl-unknown-badge-drifts       afl-unknown-badge-prior    2 ""

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
