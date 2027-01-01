#!/usr/bin/env bash
# evidence: a signed record from a judge in a T3 thread buys an extra review round and sets a new starting size, and the same record with its session line changed is refused.
# not-shown: the real pull request lookup; a stub gh answers it
# not-shown: the --branch form and the malformed thread ids, covered by the suite rows
set -u
export HIMMEL_SECRETS_KEYRING=off

[ -f "$PWD/scripts/handover/chief-kit/grant-round.sh" ] || { echo "setup: grant-round.sh is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13666.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)"

. scripts/lib/fixture-tempdir.sh || { echo "setup: no fixture library"; exit 2; }
if ! { mkdir -p "$w/src" "$w/ho" "$w/hm/.config/himmel"&& cp -R scripts "$w/src/scripts" && git init -q "$w/src" &&
        git -C "$w/src" remote add origin https://github.com/example/himmel.git &&
        fixture_nonprimary_tree "$w/src" "$w/np" && git init -q "$w/prim"; }; then
    echo "setup: no fixture tree"
    exit 2
fi
export HOME="$w/hm" HANDOVER_DIR="$w/ho" USER_SLUG=tester HIMMEL_CONFIG_DIR="$w/hm" HIMMEL_CEILINGS_LEDGER="$w/ceilings.tsv"
export HIMMEL_VERDICT_MODEL="fixture"
export HIMMEL_VERDICT_EFFORT="high"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE_NOVERDICT CLAUDE_CODE_SESSION_ID T3_THREAD_ID HIMMEL_REPO
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"

head_sha="$(printf '%040d' 1)"
printf '#!/usr/bin/env bash\necho %s\n' "'{\"headRefName\":\"feat/x\",\"headRefOid\":\"$head_sha\",\"isCrossRepository\":false,\"state\":\"OPEN\"}'" > "$w/gh"
chmod +x "$w/gh"
. scripts/lib/himmel-tmp.sh || { echo "setup: no temp root library"; exit 2; }
scratch="$(himmel_judge_scratch_legacy_root)" || { echo "setup: no evidence scratch path"; exit 2; }
mkdir -m 700 "$scratch" 2>/dev/null
if ! { [ -d "$scratch" ] && [ ! -L "$scratch" ] && [ -O "$scratch" ]; }; then
    echo "setup: the evidence scratch directory is not a directory of this user"
    exit 2
fi
evd="$(mktemp -d "$scratch/ev-13666.XXXXXX")" || { echo "setup: no evidence directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w" "$evd"' EXIT
printf 'class: other\nclass-reason: fixture\n\n## Evidence checked\n\n- read the diff\n' > "$evd/ev.md"
state="$w/prim/.git/cr-review-rounds"
mkdir -p "$state/feat"
printf '3\n' > "$state/feat/x.round"
printf '%s\n' "$head_sha" > "$state/feat/x.head"
printf '100 %s\n' "$head_sha" > "$state/feat/x.size0"

kit="$w/np/scripts/handover/chief-kit"
for q in q-round q-size q-forged; do
    answer=NO-GO
    [ "$q" != q-size ] || answer=GO
    bash "$kit/../write-verdict.sh" "$q" "$answer" "$head_sha" --pr 501 --branch feat/x --thread-id thread-1 --evidence-file "$evd/ev.md" >/dev/null ||
        { echo "setup: cannot write $q"; exit 2; }
done
forged="$(grep -rl '^# VERDICT q-forged ' "$w/ho")"
if ! { sed 's/^writer-session: .*/writer-session: t3:thread-2/' "$forged" > "$w/forged" && cp "$w/forged" "$forged"; }; then
    echo "setup: cannot change q-forged"
    exit 2
fi
grant() {
    local out rc
    out="$(GRANT_ROUND_GH="$w/gh" GRANT_ROUND_PRIMARY="$w/prim" bash "$kit/grant-round.sh" "$@" 2>&1)"
    rc=$?
    printf '%s\n' "${out//$w/<work>}" | sed 's/\.bak-[0-9T-]*/.bak-<time>/'
    return "$rc"
}
bad=""

echo "== one more review round on a T3 record"
rc=0; grant 501 "$head_sha" q-round || rc=$?
echo "   exit $rc, round $(cat "$state/feat/x.round")"
[ "$rc:$(cat "$state/feat/x.round")" = 0:2 ] || bad="$bad round-refused"

echo "== a new starting size on a T3 record"
rc=0; grant --rebaseline 501 "$head_sha" q-size || rc=$?
echo "   exit $rc, size0 $(cut -d' ' -f1 "$state/feat/x.size0")"
[ "$rc:$(cut -d' ' -f1 "$state/feat/x.size0")" = 0:rebase ] || bad="$bad size-refused"

echo "== the same kind of record with a changed session line"
printf '3\n' > "$state/feat/x.round"
rc=0; grant 501 "$head_sha" q-forged || rc=$?
echo "   exit $rc, round $(cat "$state/feat/x.round")"
[ "$rc:$(cat "$state/feat/x.round")" = 4:3 ] || bad="$bad forged-accepted"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
