#!/usr/bin/env bash
# evidence: with the long files at their recorded times the runner puts test-gate, test-adopt-sequences, test-claude-api and test-headed-arm-worker with its parts b, c, d and e each into a different one of the 20 shards, the same list of times, with the old times of the suites removed since, balances the recorded runs within the limit of 1.3, and the 16 install sequences stand once each in eleven files, at most four in one.
# verify: fix
# mutate: scripts/ci/suite-tiers.tsv::scripts/test-adopt-sequences-l.sh
# not-shown: a finished GitHub run with the new plan, the seconds of the eleven files there, and the plan for another selection of files (https://github.com/yotamleo-org/Himmel)
# billed-exempt: holds a list of test file names for the shard plan and calls no model
set -u

. scripts/lib/prim.sh || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }

arm="scripts/handover/chief-kit/test-headed-arm-worker"
heavy="scripts/evidence/test-gate.sh scripts/test-adopt-sequences.sh scripts/api-lane/test-claude-api.sh $arm.sh $arm-b.sh $arm-c.sh $arm-d.sh $arm-e.sh"
others="1028 900 854 853 814 724 606 585 574 534 528 528 525 512 504 486 481 480 428 406 405 403 400 400 388 382 381 374 372 372 362 359 355 352
346 345 338 335 335 330 329 328 322 319 305 300 299 298 295 292 286 286 285 280 271 265 263 261 259 257 253 248 247 241 241 241 240 237 236 236
235 229 228 225 224 220 216 214 214 212 211 209 208 196 196 192 191 191 190 190 188 187 185 178 176 172 169 166 162 161 161 159 158"

awk -v r="$T/root/" '/^#/ || !NF { next } { print r $0 }' scripts/ci/suite-durations.tsv > "$T/seconds.tsv" || fail "no duration file"
put() { mkdir -p "$T/root/${1%/*}" && printf '#!/usr/bin/env bash\n' > "$T/root/$1"; }
for f in $heavy scripts/ci/test-suite-concurrency.sh; do put "$f" || fail "cannot write the file list"; done
n=0
for s in $others; do
    f="scripts/zz/test-$(printf '%03d' "$n").sh"
    put "$f" || fail "cannot write the file list"
    printf '%s\t%s\n' "$T/root/$f" "$s" >> "$T/seconds.tsv"
    n=$((n + 1))
done
echo "1. the list: 8 heavy files, the suite concurrency test and $n other long files of pull request 8048 by their seconds"

mkdir "$T/shards" || fail "no scratch directory"
export SUITE_DURATIONS="$T/seconds.tsv"
plan() { bash scripts/ci/run-shell-tests.sh --list --shard "$1/20" "$T/root" > "$T/shards/$1" 2>/dev/null || echo "$1" >> "$T/red"; }
for i in $(seq 1 20); do
    plan "$i" &
    [ $((i % 4)) -ne 0 ] || wait
done
[ ! -e "$T/red" ] || fail "the runner gave no plan for a shard"

planned=0
bad=""
echo "2. the plan of the runner for 20 shards"
for i in $(seq 1 20); do
    here=""
    c=0
    for f in $heavy; do
        grep -qF -- "/$f" "$T/shards/$i" || continue
        name="${f##*/test-}"
        name="${name%.sh}"
        here="$here, ${name//-/ }"
        c=$((c + 1))
    done
    planned=$((planned + c))
    [ "$c" -gt 0 ] || continue
    echo "   shard $i: ${here#, }"
    [ "$c" -eq 1 ] || bad="$bad $i"
done
[ "$planned" -eq 8 ] || fail "the plan holds $planned of the 8 heavy files"
[ -z "$bad" ] || fail "heavy files meet in shard$bad"

echo "3. the install sequences, file by file"
for p in "" -b -d -e -f -g -h -i -j -k -l; do
    f="scripts/test-adopt-sequences$p.sh"
    [ -f "$f" ] || fail "$f is missing"
    grep -v '^[[:space:]]*#' "$f" | grep -oE '"[^"|]+\|[^"|]*\|' > "$T/here"
    c=$(grep -c . "$T/here")
    echo "   ${f##*/}: $c"
    cut -f1 scripts/ci/suite-tiers.tsv | grep -qxF -- "$f" || fail "${f##*/} has no tier"
    [ "$c" -ge 1 ] || fail "${f##*/} holds no sequence"
    [ "$c" -le 4 ] || fail "${f##*/} holds $c sequences, more than 4"
    cat "$T/here" >> "$T/sequences"
done
c=$(grep -c . "$T/sequences")
[ "$c" -eq 16 ] || fail "$c sequences, there were 16"
sort "$T/sequences" > "$T/sorted" || fail "cannot sort the sequences"
uniq -d "$T/sorted" > "$T/twice" || fail "cannot compare the sequences"
[ ! -s "$T/twice" ] || fail "a sequence stands twice"
echo "4. the slowest shard of the old runs, 1 is best, 1.3 the limit"
cp scripts/ci/suite-durations.tsv "$T/ledger.tsv" || fail "no duration file"
for row in 1879-b:166 1879:216 at-pty:12 bank-refresh:3 base:7 bus-rebind:19 context:27 cron:41 fast:345 identity:35 long-gap:9 \
    profile:5 proxy:16 queue-lock:87 seam-scrub:16 source-key:6 tier:29 wrapper-coverage:0; do
    printf 'scripts/handover/test-arm-resume-%s.sh\t%s\n' "${row%:*}" "${row#*:}" >> "$T/ledger.tsv"
done
printf 'scripts/handover/test-%s.sh\t%s\n' cap-reset-time 3 resume-slot 4 >> "$T/ledger.tsv"
bash scripts/ci/ledger-drift.sh --logs scripts/ci/fixtures/ledger-drift-2026-11-25 --ledger "$T/ledger.tsv" > "$T/balance" 2>&1
rc=$?
sed -n 's/.*slowest.floor=\([0-9.]*\).*/   \1 with this list/p' "$T/balance"
[ "$rc" -le 1 ] || { cat "$T/balance"; fail "the balance check could not finish, rc $rc"; }
[ "$rc" -eq 0 ] || fail "the list does not balance the recorded runs"
for f in $heavy; do grep -q "^$f	[1-9]" scripts/ci/suite-durations.tsv || fail "$f has no time"; done
echo "EVIDENCE-CLAIM holds"
