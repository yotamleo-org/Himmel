#!/usr/bin/env bash
# Promise: rerun-drivers.sh classifies each driver deterministically and never mutates the checkout.
# Layer: runs the real runner over synthetic driver dirs against the current HEAD.
# Nearest test: test-mutate-targets.sh replays the same # mutate: targets statically.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

cd "$(dirname "$0")/../.." || exit 1
. scripts/lib/prim.sh || exit 1
scratch=$(tmpdir) || exit 1
scratch=$(cd "$scratch" && pwd) || exit 1
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
if ! { git diff --binary HEAD > "$scratch/edits" && git clone -q --local --no-hardlinks . "$scratch/own" && cd "$scratch/own"; }; then
    echo "FAIL: no checkout of its own" >&2; exit 1
fi
if [ -s "$scratch/edits" ]; then git apply "$scratch/edits" || exit 1; fi
RUN=scripts/evidence/rerun-drivers.sh

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$3', got '$2')"; fi; }

mk() {
    local f="$scratch/d/$1.sh"
    mkdir -p "$scratch/d"
    shift
    printf '#!/usr/bin/env bash\n# evidence: synthetic\n%s\n' "$*" > "$f"
}
mk 01-holds 'echo "EVIDENCE-CLAIM holds"'
mk 02-broken 'echo "EVIDENCE-CLAIM fails: nope"; exit 1'
mk 03-timeout 'sleep 30; echo "EVIDENCE-CLAIM holds"'
mk 04-obsolete '# mutate: scripts/evidence/no-such-file.sh:3
echo "EVIDENCE-CLAIM holds"'
mk 05-live-target '# mutate: scripts/evidence/gate.sh:6
echo "EVIDENCE-CLAIM holds"'
mk 06-no-claim 'exit 0'
mk 07-writes-repo "echo x > \"\$EVIDENCE_REPO/rerun-probe.txt\"; echo \"EVIDENCE-CLAIM holds\""
printf '#!/usr/bin/env bash\necho "EVIDENCE-CLAIM holds"\n' > "$scratch/d/08-no-header.sh"

before=$(git status --porcelain --untracked-files=all; git rev-parse HEAD)

out=$(bash "$RUN" --dir "$scratch/d" --timeout 1 --report-only 2>&1); rc=$?
check "report-only exits 0 on a mixed dir" "$rc" 0
row() { printf '%s\n' "$out" | awk -F'\t' -v d="$1" 'NF > 1 && $1 ~ d { print $2 }'; }
check "passing driver holds" "$(row 01-holds)" holds
check "failing driver is broken" "$(row 02-broken)" broken
check "slow driver times out" "$(row 03-timeout)" timeout
check "missing mutate target is obsolete-target" "$(row 04-obsolete)" obsolete-target
check "resolving mutate target holds" "$(row 05-live-target)" holds
check "driver without a claim line is broken" "$(row 06-no-claim)" broken
check "driver without an evidence header is skipped" "$(row 08-no-header)" skipped
case "$out" in *"RERUN-SUMMARY drivers=8 holds=3 broken=2 timeout=1 obsolete-target=1 skipped=1"*) ok "summary counts" ;; *) bad "summary counts: $out" ;; esac

bash "$RUN" --dir "$scratch/d" --timeout 1 > /dev/null 2>&1; check "strict mode exits 1 on a failure class" "$?" 1

bash "$RUN" --driver "$scratch/d/01-holds.sh" > /dev/null 2>&1; check "strict mode exits 0 when every driver holds" "$?" 0

mkdir -p "$scratch/slow"
printf '#!/usr/bin/env bash\n# evidence: synthetic\nfor i in {1..20}; do echo row; sleep 0.3; done\necho "EVIDENCE-CLAIM holds"\n' > "$scratch/slow/01-writes.sh"
printf '#!/usr/bin/env bash\n# evidence: synthetic\necho row\nsleep 60\n' > "$scratch/slow/02-hangs.sh"
printf '#!/usr/bin/env bash\n# evidence: synthetic\nexit 137\n' > "$scratch/slow/03-killed.sh"
printf '#!/usr/bin/env bash\n# evidence: synthetic\nexit 124\n' > "$scratch/slow/04-own-code.sh"
out=$(bash "$RUN" --dir "$scratch/slow" --timeout 2 --report-only 2>&1)
check "a driver that still writes past its limit is not cut off" "$(row 01-writes)" holds
check "a silent driver is stopped" "$(row 02-hangs)" timeout
check "a driver that something else killed is broken, not timed out" "$(row 03-killed)" broken
check "a driver that exits 124 by itself is broken, not timed out" "$(row 04-own-code)" broken
case "$out" in *"02-hangs.sh after "*"no sign of progress, stopping it"*) ok "and what was seen is printed" ;; *) bad "no [LOOK] line: $out" ;; esac

out=$(bash "$RUN" --dir "$scratch/d" --limit 2 --report-only 2>&1)
case "$out" in *"drivers=2 "*) ok "--limit bounds the sweep" ;; *) bad "--limit: $out" ;; esac

bash "$RUN" --dir "$scratch/d" --timeout 1 --report-only --report "$scratch/r.tsv" > /dev/null 2>&1
check "--report writes one row per driver" "$(wc -l < "$scratch/r.tsv" | tr -d ' ')" 8

bash "$RUN" --timeout 00 --driver "$scratch/d/01-holds.sh" > /dev/null 2>&1; check "zero-padded zero --timeout exits 2" "$?" 2

mkdir -p "$scratch/many"
for i in 01 02 03 04 05 06 07 08 09 10 11 12; do cp "$scratch/d/01-holds.sh" "$scratch/many/$i.sh"; done
out=$(bash "$RUN" --dir "$scratch/many" --limit 010 --report-only 2>&1)
case "$out" in *"drivers=10 "*) ok "zero-padded --limit is decimal" ;; *) bad "--limit 010: $out" ;; esac

ln -s "$scratch/d" "$scratch/link"
out=$(bash "$RUN" --dir "$scratch/link" --timeout 1 --report-only 2>&1)
case "$out" in *"drivers=8 "*) ok "--dir follows a symlink" ;; *) bad "--dir symlink: $out" ;; esac

mkdir -p "$scratch/unr"
cp "$scratch/d/01-holds.sh" "$scratch/unr/09-unreadable.sh"
chmod 000 "$scratch/unr/09-unreadable.sh"
if [ -r "$scratch/unr/09-unreadable.sh" ]; then
    ok "unreadable driver case needs a non-root user (skipped)"
else
    check "unreadable driver is broken, not skipped" "$(bash "$RUN" --driver "$scratch/unr/09-unreadable.sh" 2>/dev/null | head -n1 | cut -f2)" broken
fi

mkdir -p "$scratch/decoy"
git -C "$scratch/decoy" init -q
echo kept > "$scratch/decoy/f.txt"
git -C "$scratch/decoy" add f.txt
git -C "$scratch/decoy" -c user.name=t -c user.email=t@invalid commit -q -m init
echo edited > "$scratch/decoy/f.txt"
echo stray > "$scratch/decoy/stray.txt"
out=$(GIT_DIR="$scratch/decoy/.git" GIT_WORK_TREE="$scratch/decoy" bash "$RUN" --driver "$scratch/d/01-holds.sh" 2>&1)
case "$out" in *"holds=1 "*) ok "ambient GIT_DIR does not stop the sweep" ;; *) bad "GIT_DIR run: $out" ;; esac
check "ambient GIT_DIR does not redirect the cleanup" "$(cat "$scratch/decoy/f.txt" "$scratch/decoy/stray.txt" 2>&1 | tr '\n' ' ')" "edited stray "

mkdir -p "$scratch/empty"
bash "$RUN" --dir "$scratch/empty" > /dev/null 2>&1; check "an empty driver dir exits 2, not a vacuous pass" "$?" 2

top=$PWD
mkdir -p "$scratch/rel"
out=$(cd "$scratch" && TMPDIR=rel bash "$top/$RUN" --driver "$scratch/d/01-holds.sh" 2>&1)
case "$out" in *"holds=1 "*) ok "a relative TMPDIR still scratches" ;; *) bad "relative TMPDIR: $out" ;; esac

fx="$scratch/fx"
mkdir -p "$fx/scripts/evidence/drivers/himmel" "$fx/scripts/lib"
cp "$RUN" "$fx/scripts/evidence/rerun-drivers.sh"
cp scripts/lib/look-timeout.sh scripts/lib/proc-tree.sh "$fx/scripts/lib/"
cp "$scratch/d/01-holds.sh" "$fx/scripts/evidence/drivers/himmel/a.sh"
git -C "$fx" init -q
git -C "$fx" add -A
git -C "$fx" -c user.name=t -c user.email=t@invalid commit -q -m fixture
printf '#!/usr/bin/env bash\n# evidence: dirty\necho "EVIDENCE-CLAIM fails: dirty"; exit 1\n' > "$fx/scripts/evidence/drivers/himmel/a.sh"
out=$(bash "$fx/scripts/evidence/rerun-drivers.sh" --report-only 2>&1)
case "$out" in *"holds=1 "*) ok "an uncommitted driver edit does not change the HEAD verdict" ;; *) bad "dirty driver: $out" ;; esac

mkdir -p "$scratch/gc"
# shellcheck disable=SC2016  # the driver body must stay literal
printf '#!/usr/bin/env bash\n# evidence: synthetic\ngit config --global rerun.probe 1 || { echo "EVIDENCE-CLAIM fails: git config --global"; exit 1; }\n[ "${GIT_AUTHOR_NAME:-}" = rerun ] || { echo "EVIDENCE-CLAIM fails: GIT_AUTHOR_NAME unset"; exit 1; }\necho "EVIDENCE-CLAIM holds"\n' > "$scratch/gc/a.sh"
gc_before=$(git config --global --list 2>/dev/null | cksum)
out=$(bash "$RUN" --dir "$scratch/gc" 2>&1)
case "$out" in *"holds=1 "*) ok "a driver may run git config --global" ;; *) bad "git config --global: $out" ;; esac
check "host git config is untouched" "$(git config --global --list 2>/dev/null | cksum)" "$gc_before"

mkdir -p "$scratch/plain"
# shellcheck disable=SC2016  # the driver bodies must stay literal
printf '#!/usr/bin/env bash\n# evidence: synthetic\n[[ $PWD == "${EVIDENCE_REPO:-}" && ! -e .git ]] || exit 2\ngit init -q && [ -f scripts/evidence/rerun-drivers.sh ] && echo "EVIDENCE-CLAIM holds"\n' > "$scratch/plain/01-no-git.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n# evidence: synthetic\ngit rev-parse -q --verify HEAD && echo "EVIDENCE-CLAIM holds"\n' > "$scratch/plain/02-git.sh"
out=$(bash "$RUN" --dir "$scratch/plain" --report-only 2>&1)
check "a driver that wants a tree without .git gets one" "$(row 01-no-git)" holds
check "the next driver has the repository again" "$(row 02-git)" holds

out=$(bash "$RUN" --driver "$scratch/d/02-broken.sh" --report-only 2>&1)
case "$out" in *"02-broken.sh, the end of its output:"*"EVIDENCE-CLAIM fails: nope"*) ok "the output of a broken driver is shown" ;; *) bad "no output of a broken driver: $out" ;; esac

bash "$RUN" --bogus > /dev/null 2>&1; check "unknown flag exits 2" "$?" 2
bash "$RUN" --limit abc > /dev/null 2>&1; check "bad --limit exits 2" "$?" 2
bash "$RUN" --timeout 0 > /dev/null 2>&1; check "bad --timeout exits 2" "$?" 2
bash "$RUN" --dir "$scratch/missing" > /dev/null 2>&1; check "missing dir exits 2" "$?" 2
bash "$RUN" --driver "$scratch/missing.sh" > /dev/null 2>&1; check "missing driver exits 2" "$?" 2

tx="$scratch/tx"
mkdir -p "$tx/scripts/evidence" "$tx/scripts/lib" "$scratch/txd"
cp scripts/lib/look-timeout.sh scripts/lib/proc-tree.sh "$tx/scripts/lib/"
cp "$RUN" scripts/evidence/mutate-resolve.awk "$tx/scripts/evidence/"
printf '%s\n' '#!/usr/bin/env bash' 'x=1' 'y=2' '# a comment line' 'dup=1' 'dup=1' > "$tx/src.sh"
mkdir -p "$scratch/outside"; cp "$tx/src.sh" "$scratch/outside/"
ln -s src.sh "$tx/link.sh"; ln -s "$scratch/outside" "$tx/linked-dir"
if [ -L "$tx/link.sh" ] && [ -f "$tx/linked-dir/src.sh" ]; then ok "the symbolic links of the fixture exist"; else bad "this file system makes no symbolic links"; fi
git -C "$tx" init -q
git -C "$tx" add -A
git -C "$tx" -c user.name=t -c user.email=t@invalid commit -q -m fixture
text_row() {
    printf '#!/usr/bin/env bash\n# evidence: synthetic\n# mutate: %s\necho "EVIDENCE-CLAIM holds"\n' "$2" > "$scratch/txd/a.sh"
    check "$1" "$(bash "$tx/scripts/evidence/rerun-drivers.sh" --driver "$scratch/txd/a.sh" --report-only 2>&1 | head -n1 | cut -f2)" "$3"
}
text_row "a text target runs its driver" 'src.sh::x=1' holds
text_row "a text target with an offset runs its driver" 'src.sh::x=1::+1' holds
text_row "a text that matches no line is obsolete-target" 'src.sh::no such text' obsolete-target
text_row "a text that matches two lines is obsolete-target" 'src.sh::dup=1' obsolete-target
text_row "a line target runs its driver" 'src.sh:2' holds
text_row "a line target on a comment is obsolete-target" 'src.sh:4' obsolete-target
text_row "a text target on a comment is obsolete-target" 'src.sh::a comment line' obsolete-target
text_row "an offset onto a comment is obsolete-target" 'src.sh::y=2::+1' obsolete-target
text_row "a text target in a symbolic link is obsolete-target" 'link.sh::x=1' obsolete-target
text_row "an absolute text target is obsolete-target" "$tx/src.sh::x=1" obsolete-target
text_row "a text target below a linked folder is obsolete-target" 'linked-dir/src.sh::x=1' obsolete-target
text_row "a text target through .. is obsolete-target" 'scripts/../src.sh::x=1' obsolete-target
text_row "a second refactor target that has moved is reported" $'src.sh::x=1\n# verify: refactor\n# mutate: src.sh::gone' obsolete-target
for n in 1 2 3; do cp "$scratch/d/01-holds.sh" "$scratch/txd/$n.sh"; done
for i in 1 2; do
    bash "$tx/scripts/evidence/rerun-drivers.sh" --dir "$scratch/txd" --shard "$i/2" --report-only --report "$scratch/part$i" > /dev/null
    check "shard $i completes" "$?" 0
    check "shard $i has half the drivers" "$(awk 'END {print NR}' "$scratch/part$i")" 2
done
check "the two shards name every driver once" "$(cut -f1 "$scratch/part1" "$scratch/part2" | sort)" "$(printf '%s\n' "$scratch/txd"/*.sh | sort)"
bash "$tx/scripts/evidence/rerun-drivers.sh" --dir "$scratch/txd" --shard "" --report-only >/dev/null 2>&1
check "empty shard is refused" "$?" 2
rm "$tx/scripts/evidence/mutate-resolve.awk"
printf '#!/usr/bin/env bash\n# evidence: synthetic\n# mutate: src.sh:2\necho "EVIDENCE-CLAIM holds"\n' > "$scratch/txd/a.sh"
out=$(bash "$tx/scripts/evidence/rerun-drivers.sh" --driver "$scratch/txd/a.sh" --report-only 2>&1); check "a missing resolver exits 2" "$?" 2
case "$out" in *"cannot open "*mutate-resolve.awk*) ok "the missing resolver is named" ;; *) bad "missing resolver: $out" ;; esac

mk 09-side "if [ -z \"\${EVIDENCE_SIDE:-}\" ]; then echo \"EVIDENCE-CLAIM holds\"; else echo \"EVIDENCE-CLAIM fails: the driver was told its side\"; exit 1; fi"
EVIDENCE_SIDE=before bash "$RUN" --driver "$scratch/d/09-side.sh" > /dev/null 2>&1; check "a re-run does not tell the driver its side" "$?" 0
mk 10-policy "if [ -z \"\${HIMMEL_LUNA_CONFIG_PATH:-}\${HIMMEL_LANE_POLICY_PATH:-}\" ] && [ \"\${HIMMEL_POLICY_FOLLOWS_HOME:-}\" = 1 ]; then echo \"EVIDENCE-CLAIM holds\"; else echo \"EVIDENCE-CLAIM fails: the driver got the caller's settings\"; exit 1; fi"
HIMMEL_LUNA_CONFIG_PATH="$scratch/outer.json" HIMMEL_LANE_POLICY_PATH="$scratch/outer-lanes.json" bash "$RUN" --driver "$scratch/d/10-policy.sh" > /dev/null 2>&1; check "a re-run does not hand the driver the caller's settings files" "$?" 0

after=$(git status --porcelain --untracked-files=all; git rev-parse HEAD)
check "the checkout is unchanged" "$after" "$before"
if [ -e rerun-probe.txt ]; then bad "driver wrote into the checkout"; else ok "driver write stayed out of the checkout"; fi

echo "rerun-drivers: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
