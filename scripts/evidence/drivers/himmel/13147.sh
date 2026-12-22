#!/usr/bin/env bash
# evidence: grant-delta.sh writes a round grant with a well-formed mac line when the PR's live head is <from> and <to> is an unpushed local commit that descends from it, and still exits 15 when <to> is an older commit, a missing commit, or the live head is neither
# verify: fix
# mutate: scripts/handover/chief-kit/grant-delta.sh::merge-base --is-ancestor
# not-shown: review-round.sh start verifying the grant's mac and consuming the pre-push grant and the real pre-push hook; descent is git merge-base --is-ancestor (https://git-scm.com/docs/git-merge-base)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

fx="$(mktemp -d "${TMPDIR:?}/ev-13147.XXXXXX")" || fail "no fixture dir" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$fx"' EXIT
kit="$fx/kit"
mkdir -p "$kit/scripts/handover" "$kit/scripts/guardrails" "$fx/hm/.config/himmel" "$fx/hroot" "$fx/bin" || fail "no fixture tree"
cp -R scripts/lib "$kit/scripts/lib" || fail "cannot copy scripts/lib"
cp -R scripts/handover/chief-kit "$kit/scripts/handover/chief-kit" || fail "cannot copy chief-kit"
cp scripts/guardrails/lib.sh "$kit/scripts/guardrails/lib.sh" || fail "cannot copy guardrails/lib.sh"
cp scripts/chokepoints.json "$kit/scripts/chokepoints.json" || fail "cannot copy the seam registry"
git -c init.defaultBranch=main init -q "$kit" || fail "cannot init the kit repo"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$fx/hm/.config/himmel/go-hmac.key"
chmod 600 "$fx/hm/.config/himmel/go-hmac.key"

repo="$fx/repo"
git -c init.defaultBranch=main init -q "$repo" || fail "cannot init the PR repo"
commit() {
    printf '%s\n' "$1" >> "$repo/f"
    git -C "$repo" add f || fail "fixture add $1"
    git -C "$repo" -c user.email=t@t.test -c user.name=t -c commit.gpgsign=false commit -q -m "$1" || fail "fixture commit $1"
    git -C "$repo" rev-parse HEAD
}
older="$(commit older)"
from="$(commit reviewed)"
to="$(commit unpushed)"
missing=0123456789abcdef0123456789abcdef01234567

cat > "$fx/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '{"headRefName":"fix/x","headRefOid":"%s","isCrossRepository":false,"state":"OPEN"}\n' "$LIVE"
STUB
chmod +x "$fx/bin/gh"

sha() {
    case "$1" in
        older) printf '%s' "$older" ;;
        from) printf '%s' "$from" ;;
        to) printf '%s' "$to" ;;
        missing) printf '%s' "$missing" ;;
    esac
}
grant() {
    out="$(cd "$kit" && env -i PATH=/usr/bin:/bin HOME="$fx/hm" HANDOVER_DIR="$fx/hroot" USER_SLUG=tuser \
        GRANT_DELTA_GH="$fx/bin/gh" GRANT_DELTA_PRIMARY="$repo" LIVE="$(sha "$1")" \
        bash "$kit/scripts/handover/chief-kit/grant-delta.sh" 7 "$(sha "$2")" "$(sha "$3")" --reason "one more round" </dev/null 2>&1)"
    rc=$?
    shown="${out//"$fx"/<fx>}"
    for n in older from to missing; do
        h="$(sha "$n")"
        shown="${shown//"$h"/<$n>}"
        shown="${shown//"${h:0:12}"/<$n>}"
    done
    echo "live=<$1> from=<$2> to=<$3> -> rc $rc: $shown"
}

grant from from older
[ "$rc" -eq 15 ] || fail "a <to> older than the live head was granted (rc $rc)"
grant from from missing
[ "$rc" -eq 15 ] || fail "a <to> missing from local git was granted (rc $rc)"
grant older from to
[ "$rc" -eq 15 ] || fail "a live head that is neither <from> nor <to> was granted (rc $rc)"
grant from from to
[ "$rc" -eq 0 ] || fail "the unpushed descendant <to> was refused while the live head is <from> (rc $rc)"
rec="${out##*$'\n'}"
grep -qx "to: $to" "$rec" || fail "the grant record does not name the unpushed <to>"
grep -q '^mac: [0-9a-f]\{64\}$' "$rec" || fail "the grant record carries no mac line"
grant to from to
[ "$rc" -eq 17 ] || fail "the pushed head re-granted the same pair (rc $rc)"
echo "EVIDENCE-CLAIM holds"
