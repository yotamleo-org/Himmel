#!/usr/bin/env bash
# test-librarian.sh — hermetic: a scratch handover root that is its own git repo,
# a scratch Jira mirror and a scratch sessions dir. Never touches the live vault.
# shellcheck disable=SC2016  # the generated stub scripts keep their $1 and $rc literal
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/handover/librarian.sh"
QL="$REPO/scripts/handover/queue-lock.sh"
PASS=0; FAIL=0
W="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/librarian.XXXXXX")" || exit 1; trap 'rm -rf "$W"' EXIT
W="$(cd "$W" && pwd -P)" || exit 1

if [ "$(uname -s)" = Darwin ]; then
  mkdir -p "$W/linux"
  printf '%s\n' '#!/bin/sh' 'if [ "$1" = -s ]; then echo Linux; else exec /usr/bin/uname "$@"; fi' > "$W/linux/uname"
  chmod +x "$W/linux/uname"
  export PATH="$W/linux:$PATH:$REPO/scripts/lib/flock-fallback"
fi

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

setage() { python3 -I -c 'import os, sys, time; t = time.time() - float(sys.argv[1]); [os.utime(p, (t, t)) for p in sys.argv[2:]]' "$@"; }
age() { local d="$1"; shift; setage "$((d * 86400))" "$@"; }
agem() { local m="$1"; shift; setage "$((m * 60))" "$@"; }
setat() { python3 -I -c 'import os, sys, time; t = time.mktime(time.strptime(sys.argv[1], "%Y-%m-%d")); [os.utime(p, (t, t)) for p in sys.argv[2:]]' "$@"; }
ym() { python3 -I -c 'import sys,time; print(time.strftime("%Y-%m", time.localtime(time.time()-int(sys.argv[1])*86400)))' "$1"; }
here() { [ -e "$1" ] && echo yes || echo no; }
count_top() { python3 -I -c 'import os, sys; print(len(os.listdir(sys.argv[1])))' "$1"; }
YM8="$(python3 -I -c 'import time; print(time.strftime("%Y-%m", time.localtime(time.time() - 8 * 3600)))')"
yn() { "$@" && echo yes || echo no; }
export HIMMELCTL_CACHE_DIR="$W/dotenv-cache" HIMMEL_CONFIG_DIR="$W/himmel-config" XDG_RUNTIME_DIR="$W/xdg" HANDOVER_REGISTRY="$W/no-registry.json"
mkdir -p "$HIMMELCTL_CACHE_DIR" "$HIMMEL_CONFIG_DIR" "$XDG_RUNTIME_DIR"; : > "$HIMMELCTL_CACHE_DIR/.env"; chmod 700 "$XDG_RUNTIME_DIR"

R="$W/handovers"; B="$R/u/himmel"; MIR="$W/mirror"; SES="$W/sessions"; NOSES="$W/no-sessions"
HIM="$W/himmel"; PROC0="$W/proc0"
mkdir -p "$B/specs/plans" "$R/.locks/queue" "$MIR" "$SES/_archive" "$NOSES" "$HIM" "$PROC0"
printf 'chains.json notes-named.md PROJ-5-doc-2026-01-01.md\n' > "$HIM/ref.txt"
git -C "$HIM" init -q . && git -C "$HIM" add -A && git -C "$HIM" -c user.email=t@t -c user.name=t commit -q -m seed
mirror() { printf -- '---\nkey: "%s"\nstatus: "%s"\nstatusCategory: "%s"\n---\n' "$1" "$2" "$3" > "$MIR/$1.md"; }
mirror PROJ-1 Done Done; mirror PROJ-2 Done Done; mirror PROJ-3 Done Done
mirror PROJ-4 Done Done; mirror PROJ-5 "In Progress" "In Progress"; mirror PROJ-6 "Won't Do" Done
worker() {
  printf '# t\n\n## Results\n\n- 10:00 LIVE — x\n- 10:05 %s — y\n' "$2" > "$B/$1"; age "$3" "$B/$1"
}

worker PROJ-1-old-wrapped-2026-01-01.md WRAPPED 60
printf '# resume\n' > "$B/PROJ-1-old-wrapped-2026-01-01-RESUME.md"; age 60 "$B/PROJ-1-old-wrapped-2026-01-01-RESUME.md"
printf '# j\n' > "$B/PROJ-1-old-wrapped-2026-01-01-judge-J1.md"; age 60 "$B/PROJ-1-old-wrapped-2026-01-01-judge-J1.md"
printf 'log\n' > "$B/PROJ-1-old-wrapped-2026-01-01.launch.log"; age 60 "$B/PROJ-1-old-wrapped-2026-01-01.launch.log"
worker PROJ-2-locked-2026-01-01.md WRAPPED 60
mkdir -p "$R/.locks/queue/u__himmel__PROJ-2-locked-2026-01-01.lock"
printf '# resume\n' > "$B/PROJ-2-locked-2026-01-01-RESUME.md"; age 60 "$B/PROJ-2-locked-2026-01-01-RESUME.md"
worker PROJ-3-young-2026-10-20.md WRAPPED 0; agem 10 "$B/PROJ-3-young-2026-10-20.md"
worker PROJ-4-done-no-wrapped-2026-01-01.md LIVE 60
worker PROJ-5-open-no-wrapped-2026-01-01.md LIVE 60
worker PROJ-6-wontdo-no-wrapped-2026-01-01.md BLOCKED 60
worker PROJ-7-mid-aged-2026-01-01.md WRAPPED 0; agem 20 "$B/PROJ-7-mid-aged-2026-01-01.md"
worker PROJ-8-halted-2026-01-01.md HALTED 60
worker HIMMEL-nextleg-2026-01-01-chief.md WRAPPED 60
printf '# plan\n' > "$B/specs/plans/p.md"; age 90 "$B/specs/plans/p.md"
printf '{}\n' > "$R/arms.jsonl"; age 90 "$R/arms.jsonl"
printf '{}\n' > "$R/admissions-ledger.jsonl"; age 90 "$R/admissions-ledger.jsonl"
printf '# s\n' > "$R/auto-arm-status-old.md"; age 30 "$R/auto-arm-status-old.md"
printf '# s\n' > "$R/auto-arm-status-new.md"; age 2 "$R/auto-arm-status-new.md"
printf '# s\n' > "$SES/old-session.md"; age 60 "$SES/old-session.md"
printf '# s\n' > "$SES/new-session.md"; age 5 "$SES/new-session.md"
printf '# s\n' > "$SES/_archive/already.md"; age 400 "$SES/_archive/already.md"
mkdir -p "$R/.locks/queue/u__himmel__PROJ-9-live-2026-10-22.lock"
printf '# t\n\n- 10:05 WRAPPED — [live](PROJ-9-live-2026-10-22.md) [r](PROJ-1-old-wrapped-2026-01-01-RESUME.md) [web](https://x.test/a.md) [wiki]([[n]])\n' > "$B/PROJ-1-old-wrapped-2026-01-01.md"
age 60 "$B/PROJ-1-old-wrapped-2026-01-01.md"
printf '# live\n\nsee [old](PROJ-1-old-wrapped-2026-01-01.md) and [q](PROJ-1-old-wrapped-2026-01-01.md?plain=1#top)\n' > "$B/PROJ-9-live-2026-10-22.md"

git -C "$R" init -q . && git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -q -m seed
git -C "$SES" init -q . && git -C "$SES" add -A && git -C "$SES" -c user.email=t@t -c user.name=t commit -q -m seed
HEAD0="$(git -C "$R" rev-parse HEAD)"

run() { LIBRARIAN_TEST_MODE=1 LIBRARIAN_HIMMEL_DIR="$HIM" LIBRARIAN_PROC_DIR="$PROC0" bash "$SUT" --root "$R" --bucket "$B" --sessions-dir "$SES" --mirror "$MIR" "$@"; }
M60="$(ym 60)"; M30="$(ym 30)"; A="$B/archive/$M60"

[ -f "$SUT" ] || { check "RED: librarian.sh exists" yes no; echo "pass=$PASS fail=$FAIL"; exit 1; }

out="$(run 2>&1)"; check "default run exits 0" 0 "$?"
check "default run is a dry run" yes "$(grep -q 'dry-run' <<< "$out" && echo yes || echo no)"
check "dry run lists the wrapped doc as a move" yes "$(grep -q '^MOVE .*PROJ-1-old-wrapped' <<< "$out" && echo yes || echo no)"
check "dry run names the locked doc as kept by K1" yes "$(grep -Eq '^KEEP ([^ ]*,)?K1(,[^ ]*)? .*PROJ-2-locked' <<< "$out" && echo yes || echo no)"
check "dry run moves nothing" "$HEAD0" "$(git -C "$R" rev-parse HEAD)"
check "dry run leaves the tree clean" "" "$(git -C "$R" status --porcelain)"
check "dry run creates no archive dir" no "$(here "$B/archive")"
out2="$(run --dry-run 2>&1)"; check "explicit --dry-run matches the default" "$out" "$out2"

run --apply >/dev/null 2>&1; check "apply exits 0" 0 "$?"
check "wrapped old doc moved" yes "$(here "$A/PROJ-1-old-wrapped-2026-01-01.md")"
check "wrapped old doc left the bucket root" no "$(here "$B/PROJ-1-old-wrapped-2026-01-01.md")"
check "RESUME sibling travelled" yes "$(here "$A/PROJ-1-old-wrapped-2026-01-01-RESUME.md")"
check "judge sibling travelled" yes "$(here "$A/PROJ-1-old-wrapped-2026-01-01-judge-J1.md")"
check "side file (launch.log) travelled" yes "$(here "$A/PROJ-1-old-wrapped-2026-01-01.launch.log")"
check "HALTED old doc moved" yes "$(here "$A/PROJ-8-halted-2026-01-01.md")"
check "Done ticket without WRAPPED moved" yes "$(here "$A/PROJ-4-done-no-wrapped-2026-01-01.md")"
check "locked doc stayed" yes "$(here "$B/PROJ-2-locked-2026-01-01.md")"
check "an old RESUME of a locked doc stayed with its parent" yes "$(here "$B/PROJ-2-locked-2026-01-01-RESUME.md")"
check "a doc inside the 30 minute grace stayed (K6)" yes "$(here "$B/PROJ-3-young-2026-10-20.md")"
check "a doc 20 minutes old stayed under the 30 minute grace (K6)" yes "$(here "$B/PROJ-7-mid-aged-2026-01-01.md")"
check "an unpinned unfinished doc moves with reason unfinished" yes "$(here "$A/PROJ-5-open-no-wrapped-2026-01-01.md")"
check "BLOCKED tail with a Won't Do ticket moved" yes "$(here "$A/PROJ-6-wontdo-no-wrapped-2026-01-01.md")"
check "an unpinned chief doc past its grace moves (chief group row)" yes "$(here "$A/HIMMEL-nextleg-2026-01-01-chief.md")"
check "specs tree untouched" yes "$(here "$B/specs/plans/p.md")"
check "arms.jsonl untouched" yes "$(here "$R/arms.jsonl")"
check "admissions-ledger.jsonl untouched" yes "$(here "$R/admissions-ledger.jsonl")"
check "old auto-arm-status moved" yes "$(here "$R/archive/auto-arm-status/$M30/auto-arm-status-old.md")"
check "young auto-arm-status stayed" yes "$(here "$R/auto-arm-status-new.md")"
check "old session moved" yes "$(here "$SES/_archive/$M60/old-session.md")"
check "young session stayed" yes "$(here "$SES/new-session.md")"
check "old _archive session untouched" yes "$(here "$SES/_archive/already.md")"

IDX="$A/_index.md"
check "index file written" yes "$(here "$IDX")"
check "one index line per moved file in the month (4 of PROJ-1 + PROJ-4, 5, 6, 8 + the chief doc = 9)" 9 "$(grep -c '^- ' "$IDX")"
check "index line names the doc" yes "$(grep -q 'PROJ-1-old-wrapped-2026-01-01.md' "$IDX" && echo yes || echo no)"
check "index line carries the ticket" yes "$(grep -q 'PROJ-4' "$IDX" && echo yes || echo no)"
check "unfinished doc's index reason is unfinished" yes "$(grep -q 'PROJ-5-open-no-wrapped-2026-01-01.md | PROJ-5 | .* | unfinished | from ' "$IDX" && echo yes || echo no)"
check "chief doc's index reason is chief" yes "$(grep -q 'HIMMEL-nextleg-2026-01-01-chief.md | .* | chief | from ' "$IDX" && echo yes || echo no)"

check "moves are staged renames (9 bucket + 1 auto-arm)" 10 "$(git -C "$R" status --porcelain | grep -c '^R')"
check "no deletion" 0 "$(git -C "$R" status --porcelain | grep -c '^ \?D')"
check "session move is a staged rename" 1 "$(git -C "$SES" status --porcelain | grep -c '^R')"

check "moved doc's link to a live doc rewritten" yes "$(grep -q '](../../PROJ-9-live-2026-10-22.md)' "$A/PROJ-1-old-wrapped-2026-01-01.md" && echo yes || echo no)"
check "moved doc's link to its moved sibling kept" yes "$(grep -q '](PROJ-1-old-wrapped-2026-01-01-RESUME.md)' "$A/PROJ-1-old-wrapped-2026-01-01.md" && echo yes || echo no)"
check "web link left alone" yes "$(grep -q '](https://x.test/a.md)' "$A/PROJ-1-old-wrapped-2026-01-01.md" && echo yes || echo no)"
check "a staying doc that links to a moved doc is not rewritten" yes "$(grep -q '](PROJ-1-old-wrapped-2026-01-01.md)' "$B/PROJ-9-live-2026-10-22.md" && echo yes || echo no)"
check "and its query-and-fragment link is not rewritten either" yes "$(grep -q '](PROJ-1-old-wrapped-2026-01-01.md?plain=1#top)' "$B/PROJ-9-live-2026-10-22.md" && echo yes || echo no)"

before="$(git -C "$R" status --porcelain | sort | tr '\n' ' ')"
out3="$(run --apply 2>&1)"; check "second apply exits 0" 0 "$?"
check "second apply moves nothing" "$before" "$(git -C "$R" status --porcelain | sort | tr '\n' ' ')"
check "second apply adds no index line" 9 "$(grep -c '^- ' "$IDX")"
check "second apply reports zero moves" yes "$(grep -q 'moved=0' <<< "$out3" && echo yes || echo no)"

worker PROJ-1-clash-2026-01-01.md WRAPPED 60; mkdir -p "$A"; printf 'keep\n' > "$A/PROJ-1-clash-2026-01-01.md"
git -C "$R" add -A; run --apply >/dev/null 2>&1
check "a re-created file whose name is already in the month folder moves as <name>.dup-1" yes "$(here "$A/PROJ-1-clash-2026-01-01.md.dup-1")"
check "the destination is never overwritten" keep "$(head -1 "$A/PROJ-1-clash-2026-01-01.md")"
check "the source left the bucket" no "$(here "$B/PROJ-1-clash-2026-01-01.md")"
check "and its index row has reason duplicate" yes "$(grep -q 'PROJ-1-clash-2026-01-01.md.dup-1 | .* | duplicate | from ' "$IDX" && echo yes || echo no)"

NOROOT=0; [ "$(id -u)" -ne 0 ] && NOROOT=1
if [ "$NOROOT" = 1 ]; then
worker PROJ-1-failmv-2026-01-01.md WRAPPED 60
printf 'see [f](PROJ-1-failmv-2026-01-01.md)\n' >> "$B/PROJ-9-live-2026-10-22.md"
git -C "$R" add -A; chmod 555 "$A"
run --apply >/dev/null 2>&1; check "failed move exits 1" 1 "$?"
chmod 755 "$A"
check "failed move: doc stayed" yes "$(here "$B/PROJ-1-failmv-2026-01-01.md")"
check "failed move: referrer link untouched" yes "$(grep -q '](PROJ-1-failmv-2026-01-01.md)' "$B/PROJ-9-live-2026-10-22.md" && echo yes || echo no)"
fi

printf '# s\n' > "$R/auto-arm-status-held.md"; age 30 "$R/auto-arm-status-held.md"
mkdir -p "$R/.locks/queue/auto-arm-status-held.lock"; git -C "$R" add -A
out5="$(run --apply 2>&1)"
check "a locked auto-arm-status note stayed" yes "$(here "$R/auto-arm-status-held.md")"
check "and was reported as locked" yes "$(grep -q '^SKIP locked .*auto-arm-status-held' <<< "$out5" && echo yes || echo no)"

worker PROJ-1-grp-2026-01-01.md WRAPPED 60
printf '# r\n' > "$B/PROJ-1-grp-2026-01-01-RESUME.md"; age 60 "$B/PROJ-1-grp-2026-01-01-RESUME.md"
git -C "$R" add -A
mkdir -p "$W/stubbin"; REAL_GIT="$(command -v git)"
printf '#!/usr/bin/env bash\ncase "$*" in *"mv -- PROJ-1-grp-2026-01-01.md "*) echo "stub: refused" >&2; exit 1 ;; esac\nexec %q "$@"\n' "$REAL_GIT" > "$W/stubbin/git"
chmod +x "$W/stubbin/git"
PATH="$W/stubbin:$PATH" run --apply >/dev/null 2>&1; check "a failed group member exits 1" 1 "$?"
check "the group's primary stayed" yes "$(here "$B/PROJ-1-grp-2026-01-01.md")"
check "its already-moved RESUME is back in the bucket" yes "$(here "$B/PROJ-1-grp-2026-01-01-RESUME.md")"
check "nothing of the group sits in the archive or the index" 0 "$(grep -rc 'PROJ-1-grp' "$A" 2>/dev/null | awk -F: '{s+=$2} END{print s+0}')"
check "and git shows no rename for the group" 0 "$(git -C "$R" status --porcelain | grep -c 'grp.*->')"
run --apply >/dev/null 2>&1; check "the next clean run moves the group whole" 2 "$(find "$A" -name 'PROJ-1-grp*' | wc -l | tr -d ' ')"

A100="$B/archive/$(ym 100)"; printf 'not a dir\n' > "$A100"
worker PROJ-1-lnkB-2026-01-01.md WRAPPED 60
worker PROJ-1-lnkA-2026-01-01.md WRAPPED 100
printf 'see [b](PROJ-1-lnkB-2026-01-01.md)\n' >> "$B/PROJ-1-lnkA-2026-01-01.md"; age 100 "$B/PROJ-1-lnkA-2026-01-01.md"
git -C "$R" add -A
out6="$(run --apply 2>&1)"; check "a split batch exits 1" 1 "$?"
check "a failed mkdir is reported, not a traceback" 0 "$(grep -c 'Traceback' <<< "$out6")"
check "and named as a mkdir failure" yes "$(grep -q '^FAIL mkdir ' <<< "$out6" && echo yes || echo no)"
rm -f "$A100"
check "the failed doc stayed" yes "$(here "$B/PROJ-1-lnkA-2026-01-01.md")"
check "its sibling in the writable month moved" yes "$(here "$A/PROJ-1-lnkB-2026-01-01.md")"
check "and the stayer is not rewritten to the moved doc's new place" yes \
  "$(grep -q '](PROJ-1-lnkB-2026-01-01.md)' "$B/PROJ-1-lnkA-2026-01-01.md" && echo yes || echo no)"

worker PROJ-2-locked-2026-01-01.extra.md WRAPPED 60
worker PROJ-1-cref-2026-01-01.md WRAPPED 60
printf 'see [c](PROJ-1-cref-2026-01-01.md)\n' >> "$A/HIMMEL-nextleg-2026-01-01-chief.md"
worker "PROJ-1-sp ace-2026-01-01.md" WRAPPED 60
printf 'see [s](PROJ-1-sp%%20ace-2026-01-01.md)\n' >> "$B/PROJ-9-live-2026-10-22.md"
git -C "$R" add -A; run --apply >/dev/null 2>&1
check "a sibling of a locked parent stayed" yes "$(here "$B/PROJ-2-locked-2026-01-01.extra.md")"
check "the doc moved" yes "$(here "$A/PROJ-1-cref-2026-01-01.md")"
check "a percent-encoded link in a staying doc is not rewritten" yes \
  "$(grep -q '](PROJ-1-sp%20ace-2026-01-01.md)' "$B/PROJ-9-live-2026-10-22.md" && echo yes || echo no)"

worker PROJ-1-race1-2026-01-01.md WRAPPED 60
worker PROJ-1-race2-2026-01-01.md WRAPPED 60
git -C "$R" add -A
printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\ncase "$*" in *"mv -- PROJ-1-race1-2026-01-01.md "*) mkdir -p "%s/u__himmel__PROJ-1-race2-2026-01-01.lock" ;; esac\nexit $rc\n' "$REAL_GIT" "$R/.locks/queue" > "$W/stubbin/git"
PATH="$W/stubbin:$PATH" run --apply >/dev/null 2>&1; check "a late lock is a skip, not a failure (exit 0)" 0 "$?"
check "the doc planned first moved" yes "$(here "$A/PROJ-1-race1-2026-01-01.md")"
check "the doc locked after planning stayed" yes "$(here "$B/PROJ-1-race2-2026-01-01.md")"

worker PROJ-1-untracked-2026-01-01.md WRAPPED 60
printf 'x\n' > "$B/PROJ-1-untracked-2026-01-01.ignored.log"; age 60 "$B/PROJ-1-untracked-2026-01-01.ignored.log"
printf '*.ignored.log\n' > "$R/.gitignore"
run --apply >/dev/null 2>&1
check "an untracked doc moved" yes "$(here "$A/PROJ-1-untracked-2026-01-01.md")"
check "an ignored side file moved with it" yes "$(here "$A/PROJ-1-untracked-2026-01-01.ignored.log")"
check "the untracked move is a plain rename, not a staged one" 0 "$(git -C "$R" status --porcelain | grep -c 'PROJ-1-untracked.*->')"
check "and the index row says untracked" yes "$(grep -c 'PROJ-1-untracked-2026-01-01.md | .*untracked' "$IDX" | sed 's/[1-9][0-9]*/yes/;s/^0$/no/')"

worker PROJ-31-cited-2026-01-01.md WRAPPED 60
worker PROJ-32-uncited-2026-01-01.md WRAPPED 60
worker PROJ-33-nearmiss-2026-01-01.md WRAPPED 60
worker PROJ-34-suffixed-2026-01-01.md WRAPPED 60
worker PROJ-35-prefixed-2026-01-01.md WRAPPED 60
worker PROJ-36-linked-2026-01-01.md WRAPPED 60
CIT="$W/compounded"; mkdir -p "$CIT/themes"
printf '# week\n\n## PROJ-31\n- outcome: merged\n\nalso PROJ-331 and PROJ-3 and PROJ-34suffix and foo_PROJ-35\n' > "$CIT/2026-W43.md"
printf 'cites PROJ-36\n' > "$W/outside-cite.md"; ln -s "$W/outside-cite.md" "$CIT/linked.md"
git -C "$R" add -A
out7="$(run 2>&1)"
check "gate off by default: an uncited doc is a move" yes "$(grep -q '^MOVE .*PROJ-32-uncited' <<< "$out7" && echo yes || echo no)"
out8="$(run --require-cited "$CIT" 2>&1)"; check "gated dry run exits 0" 0 "$?"
check "gated: a cited key's doc is a move" yes "$(grep -q '^MOVE .*PROJ-31-cited' <<< "$out8" && echo yes || echo no)"
check "gated: an uncited key's doc is skipped and named" yes "$(grep -q '^SKIP uncited .*PROJ-32-uncited' <<< "$out8" && echo yes || echo no)"
check "gated: a key that is only a prefix of a cited one (PROJ-33 vs PROJ-331) is uncited" yes "$(grep -q '^SKIP uncited .*PROJ-33-nearmiss' <<< "$out8" && echo yes || echo no)"
check "gated: a key followed by letters (PROJ-34suffix) is not a citation of PROJ-34" yes "$(grep -q '^SKIP uncited .*PROJ-34-suffixed' <<< "$out8" && echo yes || echo no)"
check "gated: a key after an underscore (foo_PROJ-35) is not a citation of PROJ-35" yes "$(grep -q '^SKIP uncited .*PROJ-35-prefixed' <<< "$out8" && echo yes || echo no)"
check "gated: a note that is a symlink out of the dir cites nothing" yes "$(grep -q '^SKIP uncited .*PROJ-36-linked' <<< "$out8" && echo yes || echo no)"
check "gated: the summary counts the uncited docs it skipped" yes "$(grep -q "uncited=$(grep -c '^SKIP uncited' <<< "$out8")[) ]" <<< "$out8" && echo yes || echo no)"
check "gated: the summary has no uncited field when the gate is off" no "$(grep -q 'uncited=' <<< "$out7" && echo yes || echo no)"
run --apply --require-cited "$CIT" >/dev/null 2>&1; check "gated apply exits 0" 0 "$?"
check "gated apply: the cited doc moved" yes "$(here "$A/PROJ-31-cited-2026-01-01.md")"
check "gated apply: the uncited doc stayed" yes "$(here "$B/PROJ-32-uncited-2026-01-01.md")"
printf '# theme\n\n- a lesson (PROJ-32)\n' > "$CIT/themes/t.md"
run --apply --require-cited "$CIT" >/dev/null 2>&1
check "once a theme note cites the key, the doc moves" yes "$(here "$A/PROJ-32-uncited-2026-01-01.md")"
check "a near-miss key still stays" yes "$(here "$B/PROJ-33-nearmiss-2026-01-01.md")"
bash "$SUT" --root "$R" --bucket "$B" --sessions-dir "$SES" --mirror "$MIR" --require-cited "$W/no-such-dir" >/dev/null 2>&1
check "a missing --require-cited dir exits 2" 2 "$?"

bash "$SUT" --root "$W/nope" --bucket "$B" >/dev/null 2>&1; check "missing root exits 2" 2 "$?"
bash "$SUT" --bogus >/dev/null 2>&1; check "unknown flag exits 2" 2 "$?"

FN=0; D="PROJ-5-doc-2026-01-01.md"
fresh() {
  FN=$((FN+1)); FR="$W/f$FN"; FB="$FR/u/himmel"; FP="$FR.proc"
  mkdir -p "$FB" "$FR/.locks/queue" "$FP"; git -C "$FR" init -q .
  LH_HOOK=""; LH_GIT=""; LH_WAIT=""; LH_PROC=""; LH_HIM=""; LH_SUT=""; LH_NOW=""; out=""
}
secs() { case "$1" in *h) echo $((${1%h} * 3600)) ;; *m) echo $((${1%m} * 60)) ;; *d) echo $((${1%d} * 86400)) ;; esac; }
mk() { mkdir -p "$(dirname "$FB/$1")"; printf '%s\n' "${3:-body}" > "$FB/$1"; setage "$(secs "$2")" "$FB/$1"; }
mkd() { mkdir -p "$(dirname "$FB/$1")"; printf '# t\n\n## Results\n\n- 10:00 LIVE — x\n' > "$FB/$1"; setage "$(secs "$2")" "$FB/$1"; }
seal() { git -C "$FR" add -A; git -C "$FR" -c user.email=t@t -c user.name=t commit -q -m seed; }
lib() {
  env LIBRARIAN_TEST_MODE=1 LIBRARIAN_HIMMEL_DIR="${LH_HIM:-$HIM}" LIBRARIAN_PROC_DIR="${LH_PROC:-$FP}" \
    ${LH_HOOK:+LIBRARIAN_PRE_MOVE_HOOK="$LH_HOOK"} ${LH_GIT:+LIBRARIAN_GIT="$LH_GIT"} ${LH_WAIT:+LIBRARIAN_BUSY_WAIT="$LH_WAIT"} ${LH_NOW:+LIBRARIAN_NOW="$LH_NOW"} \
    bash "${LH_SUT:-$SUT}" --root "$FR" --bucket "$FB" --sessions-dir "$NOSES" --mirror "$MIR" "$@" 2>&1
}
has_keep() { awk -v f="$FB/$1" -v p="$2" '$1=="KEEP" && $3==f {n=split($2,a,","); for(i=1;i<=n;i++) if(a[i]==p) ok=1} END{exit !ok}' <<< "$out"; }
has_move() { awk -v f="$FB/$1" '$1=="MOVE" && $2==f {ok=1} END{exit !ok}' <<< "$out"; }
has_line() { grep -q -- "$1" <<< "$out"; }
slug_of() { printf 'u__himmel__%s' "${1%.md}"; }
ql_acquire() { HANDOVER_DIR="$FR" QUEUE_LOCK_SESSION_SCOPE=tl bash "$QL" acquire "$1" >/dev/null 2>&1; }
mkproc() { local d="$FP/$1"; mkdir -p "$d"; shift; printf '%s\0' "$@" > "$d/cmdline"; }
arm_row() {
  local stamp; stamp="$(python3 -I -c 'import sys,time; print(time.strftime("%Y%m%d%H%M", time.localtime(time.time()+int(sys.argv[1]))))' "$2")"
  printf '{"host":"h","handover":"%s","handover-key":"root-relative:u/himmel/%s","ticket":"PROJ-5","fire-at":"%s","task-name":"t"}\n' "$1" "${1##*/}" "$stamp" >> "$FR/.locks/arms.jsonl"
}
HOLD=0
hold_flock() {
  HOLD=$((HOLD+1)); HG="$W/hold$HOLD.go"; HR="$W/hold$HOLD.rel"; mkfifo "$HG" "$HR"; exec 8<>"$HG"
  flock "$1" bash -c 'exec 7<>"$2"; exec 6<>"$1"; echo ready >&6; read -r -t 120 -u 7 _x' bash "$HG" "$HR" &
  read -r -t 20 -u 8 _x; exec 8>&-
}
release_hold() { exec 7<>"$HR"; printf 'go\n' >&7; exec 7>&-; wait; }
manifest() {
  printf '{"schema":1,"workers":[{"doc":"%s/%s","label":"%s","lane":"native"%s}]}\n' "$FB" "$2" "$3" "${4:-}" > "$FB/$1.fleet.json"
}
mkstub() {
  SN=$((SN+1)); ST="$W/stree$SN"; mkdir -p "$ST/scripts/handover"
  cp "$SUT" "$ST/scripts/handover/librarian.sh"
  ln -s "$REPO/scripts/lib" "$ST/scripts/lib"; ln -s "$REPO/scripts/handover/chief-kit" "$ST/scripts/handover/chief-kit"
  printf '%s\n' "$2" > "$ST/sweep.out"; printf '%s' "$1" > "$ST/sweep.rc"
  printf '#!/usr/bin/env bash\nif [ "$1" = status ] && [ "${2:-}" = --sweep ]; then cat "%s"; exit "$(cat "%s")"; fi\nexec bash "%s" "$@"\n' "$ST/sweep.out" "$ST/sweep.rc" "$QL" > "$ST/scripts/handover/queue-lock.sh"
  LH_SUT="$ST/scripts/handover/librarian.sh"
}
SN=0

fresh; mkd "$D" 8h; seal
out="$(lib)"; check "K1 free does not pin" yes "$(yn has_move "$D")"
ql_acquire "$FB/$D"; out="$(lib)"
check "K1 fresh lock keeps" yes "$(yn has_keep "$D" K1)"
for st in "STALE-DEAD" "IDLE-HELD?" "CORRUPT" "OK"; do
  fresh; mkd "$D" 8h; seal; mkstub 20 "slug=$(slug_of "$D") session=s host=h age=100000s status=$st"
  out="$(lib)"; check "K1 $st lock keeps (sweep rc 20 is readable)" yes "$(yn has_keep "$D" K1)"
done
fresh; mkd "$D" 8h; seal; mkstub 0 "slug=u__himmel__other session=s host=h age=1s status=OK"
out="$(lib)"; check "K1 a lock of another doc does not pin this one" yes "$(yn has_move "$D")"
fresh; mkd "$D" 8h; seal; mkstub 1 ""
out="$(lib --apply)"; rc=$?
check "K1 sweep rc 1 prints SKIP unreadable K1" yes "$(yn has_line '^SKIP unreadable K1')"
check "K1 sweep rc 1 moves nothing" yes "$(here "$FB/$D")"
check "K1 sweep rc 1 keeps rc 0" 0 "$rc"

fresh; mkd "$D" 8h; seal; out="$(lib)"
check "K2 no arms file pins nothing" yes "$(yn has_move "$D")"
arm_row "$FB/$D" 3600; out="$(lib)"
check "K2 a pending arm row keeps the doc" yes "$(yn has_keep "$D" K2)"
fresh; mkd "$D" 8h; seal; arm_row "$FB/$D" -172800; out="$(lib)"
check "K2 a row fired 2 days ago pins nothing" yes "$(yn has_move "$D")"
fresh; mkd "$D" 8h; seal; mkdir -p "$FR/.locks/arms.jsonl"; out="$(lib --apply)"
check "unreadable arms file prints SKIP unreadable K2 and moves nothing in the bucket" yes "$(yn has_line '^SKIP unreadable K2')"
check "unreadable arms file: the doc stayed" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; seal; printf 'not json\n' > "$FR/.locks/arms.jsonl"; out="$(lib --apply)"
check "a malformed arms row moves nothing in the bucket" yes "$(yn has_line '^SKIP unreadable K2')"
check "a malformed arms row: the doc stayed" yes "$(here "$FB/$D")"

fresh; mkd "$D" 8h; seal; out="$(lib)"
check "K3 an empty proc dir pins nothing" yes "$(yn has_move "$D")"
mkproc 101 claude "load $FB/$D and continue"; out="$(lib)"
check "K3 load <abs doc> and continue keeps" yes "$(yn has_keep "$D" K3)"
fresh; mkd "$D" 8h; seal; mkproc 102 claude -n "${D%.md}"; out="$(lib)"
check "K3 -n <stem> keeps" yes "$(yn has_keep "$D" K3)"
fresh; mkd "$D" 8h; seal; mkproc 103 claude --name "${D%.md}"; out="$(lib)"
check "K3 --name <stem> keeps" yes "$(yn has_keep "$D" K3)"
fresh; mkd "$D" 8h; seal; mkproc 104 bash "$FB/$D"; out="$(lib)"
check "K3 absolute path argument keeps" yes "$(yn has_keep "$D" K3)"
fresh; mkd "$D" 8h; seal
mkfifo "$W/k3.up" || exit 1
python3 -I -c 'import time; print("up", flush=True); time.sleep(300)' "$FB/$D" > "$W/k3.up" & SLP=$!
read -r _ < "$W/k3.up" || exit 1
if [ -d /proc ]; then
  out="$(LH_PROC=/proc lib)"
else
  args="$(ps -ww -p "$SLP" -o command=)"
  case "$args" in *" $FB/$D") mkproc "$SLP" "$FB/$D" ;; esac
  out="$(lib)"
fi
kill "$SLP" 2>/dev/null; wait "$SLP" 2>/dev/null
check "K3 a real sleep process whose argv names the doc keeps" yes "$(yn has_keep "$D" K3)"
fresh; mkd "$D" 8h; seal; out="$(LH_PROC="$W/no-such-proc" lib --apply)"
check "K3 no readable proc dir moves nothing in the bucket" yes "$(yn has_line '^SKIP unreadable K3')"
check "K3 no readable proc dir: the doc stayed" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; seal; mkdir -p "$FP/105/cmdline"; out="$(lib --apply)"
check "K3 a proc dir with hidden pids moves nothing in the bucket" yes "$(yn has_line '^SKIP unreadable K3')"
check "K3 a proc dir with hidden pids: the doc stayed" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; seal; mkdir -p "$FP/106"; out="$(lib)"
check "K3 a pid that exits between listing and read is skipped, not unreadable" yes "$(yn has_move "$D")"
fresh; mkd "$D" 8h; seal; mkdir -p "$W/noflock"
for c in python3 git bash env mktemp dirname rm cat tr sed uname date sort head basename awk grep mkdir cp ln ls find stat jq; do
  p="$(command -v "$c" 2>/dev/null)" && [ -n "$p" ] && ln -sf "$p" "$W/noflock/$c"
done
out="$(PATH="$W/noflock" LIBRARIAN_TEST_MODE=1 LIBRARIAN_HIMMEL_DIR="$HIM" LIBRARIAN_PROC_DIR="$FP" bash "$SUT" --root "$FR" --bucket "$FB" --sessions-dir "$NOSES" --mirror "$MIR" --apply 2>&1)"
check "no flock binary prints SKIP platform" yes "$(yn has_line '^SKIP platform')"
check "no flock binary moves nothing in the bucket" yes "$(here "$FB/$D")"

CH="HIMMEL-nextleg-2026-01-01HA-c"; W1="PROJ-5-w1-2026-01-01.md"
chief_fixture() {
  mkd "$CH.md" "$1"; mkd "$W1" 8h; mk launch/launch-N1.sh 8h; manifest "$CH" "$W1" N1
  printf 'deadbeef  %s/launch/launch-N1.sh\n' "$FB" > "$FB/$CH.launchers.sha256"; setage "$(secs 8h)" "$FB/$CH.launchers.sha256" "$FB/$CH.fleet.json"
  [ "$2" = yes ] && { mkd "$CH-HANDOFF.md" "$1"; }
  seal
}
fresh; chief_fixture 10h no; out="$(lib)"
check "K4 a live chief keeps its rows' docs" yes "$(yn has_keep "$W1" K4)"
check "K4 a live chief keeps their launchers" yes "$(yn has_keep launch/launch-N1.sh K4)"
check "K4 a live chief keeps its sidecar" yes "$(yn has_keep "$CH.launchers.sha256" K4)"
check "K4 a live chief keeps its own doc" yes "$(yn has_keep "$CH.md" K4)"
fresh; chief_fixture 7h yes; out="$(lib)"
check "K4 a chief with a HANDOFF and a 7-hour-old doc releases its docs" yes "$(yn has_move "$W1")"
check "K4 and its launcher" yes "$(yn has_move launch/launch-N1.sh)"
check "K4 and its own group" yes "$(yn has_move "$CH.md")"
fresh; chief_fixture 10h no; printf '{"schema":1,"workers":[{"doc":"%s/%s"}]}\n' "$FB" "$W1" > "$FB/HIMMEL-nextleg-2026-01-01HB-stale.fleet.json"
setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HB-stale.fleet.json"; seal; out="$(lib)"
check "K4 two stale manifests naming each other's workers release nothing while either chief is live" yes "$(yn has_keep "$W1" K4)"
fresh; chief_fixture 7h yes; printf 'not json\n' > "$FB/$CH.fleet.json"; setage "$(secs 8h)" "$FB/$CH.fleet.json"; out="$(lib)"
check "a manifest that is not JSON keeps its chief group" yes "$(yn has_keep "$CH.md" K4)"
check "a manifest that is not JSON keeps every doc" yes "$(yn has_keep "$W1" K4)"

fresh; chief_fixture 7h yes; manifest "$CH" "$W1" N1 ',"t3_thread":"T-1"'; setage "$(secs 8h)" "$FB/$CH.fleet.json"; out="$(lib)"
check "K5 a t3_thread row keeps its doc" yes "$(yn has_keep "$W1" K5)"
check "K5 and its chief group even with a HANDOFF" yes "$(yn has_keep "$CH.md" K5)"

fresh; mkd "$D" 20m; mkd PROJ-5-b-2026-01-01.md 1h; seal; out="$(lib)"
check "K6 a file inside 30 minutes stays" yes "$(yn has_keep "$D" K6)"
check "K6 at 1 hour a file reports MOVE" yes "$(yn has_move PROJ-5-b-2026-01-01.md)"
fresh; mkd "$CH.md" 5h; mkd "$CH-HANDOFF.md" 5h; mk "$CH.board.json" 8h; seal; out="$(lib)"
check "K6 a chief doc inside 6 hours keeps its group" yes "$(yn has_keep "$CH.board.json" K6)"

fresh; mk wt/.git 8h; mkd wt/PROJ-1-N1-x-2026-11-01.md 8h; mk notes/x.md 8h; mk launch/launch-N9.sh 8h; mk real.md 8h
ln -s "$FB/real.md" "$FB/link.md"; seal; out="$(lib --apply)"
check "K7 a launch/ launcher moves" yes "$(here "$FB/archive/$YM8/launch-N9.sh")"
check "K7 a symlink stays" yes "$([ -L "$FB/link.md" ] && echo yes || echo no)"
check "K7 a nested folder file stays" yes "$(here "$FB/notes/x.md")"
check "K7 a file inside a worktree folder stays" yes "$(here "$FB/wt/PROJ-1-N1-x-2026-11-01.md")"

fresh; mk chains.json 8h; mk other.json 8h; mk notes-named.md 8h; mkd "$D" 8h; seal; out="$(lib)"
check "K8 a basename named in a tracked himmel file stays" yes "$(yn has_keep chains.json K8)"
check "K8 a non-session note named in a himmel file stays" yes "$(yn has_keep notes-named.md K8)"
check "K8 a basename no himmel file names reports MOVE" yes "$(yn has_move other.json)"
check "K8 a session doc named in a himmel file reports MOVE" yes "$(yn has_move "$D")"
fresh; mk chains.json 8h; mkd "$D" 8h; seal; out="$(LH_HIM="$W/no-such-himmel" lib)"
check "a missing himmel checkout keeps every non-session file (K8)" yes "$(yn has_keep chains.json K8)"
check "a missing himmel checkout still moves a session doc" yes "$(yn has_move "$D")"
out="$(LH_HIM="$W/no-such-himmel" lib --apply)"
check "apply with a missing himmel checkout: the non-session control stays" yes "$(here "$FB/chains.json")"
check "apply with a missing himmel checkout: the session doc moved" no "$(here "$FB/$D")"

fresh; mk owed.jsonl 2d; mk roadmap-drift.tsv 2d; mk silent-act.state 2d; mk table.tsv 8d; seal; out="$(lib)"
check "K9 a ledger appended within 7 days stays (owed.jsonl)" yes "$(yn has_keep owed.jsonl K9)"
check "K9 a ledger appended within 7 days stays (roadmap-drift.tsv)" yes "$(yn has_keep roadmap-drift.tsv K9)"
check "K9 a ledger appended within 7 days stays (silent-act.state)" yes "$(yn has_keep silent-act.state K9)"
check "a table untouched for 8 days reports MOVE" yes "$(yn has_move table.tsv)"

fresh; mk x.lock 8h; seal; out="$(lib)"
check "K10 an unheld lock file reports MOVE" yes "$(yn has_move x.lock)"
hold_flock "$FB/x.lock"; out="$(lib)"; release_hold
check "K10 a lock file held by another process stays" yes "$(yn has_keep x.lock K10)"
if [ "$NOROOT" = 1 ]; then
  fresh; mk x.lock 8h; seal; chmod 000 "$FB/x.lock"; out="$(lib)"; chmod 644 "$FB/x.lock"
  check "a lock file that cannot be opened keeps its group (K10)" yes "$(yn has_keep x.lock K10)"
  fresh; mk x.lock 8h; mkd "$D" 8h; seal; chmod 000 "$FB/x.lock"; out="$(lib --apply)"; chmod 644 "$FB/x.lock"
  check "apply with an unopenable lock file: it stays" yes "$(here "$FB/x.lock")"
fi

fresh; mkd "$D" 8h; mk wave-w1.json 8h; mk other-wave.json 8h; mkd PROJ-5-named-2026-01-01.md 8h
printf '# t\n\nuses wave-w1.json and PROJ-5-named-2026-01-01.md\n- 10:00 LIVE — x\n' > "$FB/$D"; setage "$(secs 8h)" "$FB/$D"; seal
out="$(lib)"; check "K11 control: with no pin on the doc the wave file moves" yes "$(yn has_move wave-w1.json)"
ql_acquire "$FB/$D"; out="$(lib)"
check "K11 a wave file named in a live doc stays" yes "$(yn has_keep wave-w1.json K11)"
check "K11 a file no live doc names reports MOVE" yes "$(yn has_move other-wave.json)"
check "K11 a worker doc named only in that text reports MOVE" yes "$(yn has_move PROJ-5-named-2026-01-01.md)"
if [ "$NOROOT" = 1 ]; then
  chmod 000 "$FB/$D"; out="$(lib)"; chmod 644 "$FB/$D"
  check "an unreadable pinned doc keeps every non-session file (K11)" yes "$(yn has_keep other-wave.json K11)"
  chmod 000 "$FB/$D"; out="$(lib --apply)"; chmod 644 "$FB/$D"
  check "apply with an unreadable pinned doc: the non-session control stays" yes "$(here "$FB/other-wave.json")"
fi

now_iso() { python3 -I -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time()+int(sys.argv[1]))))' "$1"; }
fresh; mk cloud-brief-PROJ-7.md 8h; mk cloud-brief-PROJ-8.md 8h; mk cloud-briefs/cloud-brief-PROJ-9.md 8h
printf '{"ticket":"PROJ-7","brief":"%s/cloud-brief-PROJ-7.md","time":"%s"}\n' "$FB" "$(now_iso -86400)" > "$FB/cloud-route.jsonl"
printf '{"ticket":"PROJ-9","brief":"%s/cloud-briefs/cloud-brief-PROJ-9.md","time":"%s"}\n' "$FB" "$(now_iso -3600)" >> "$FB/cloud-route.jsonl"
printf '{"ticket":"PROJ-8","brief":"%s/cloud-brief-PROJ-8.md","time":"%s"}\n' "$FB" "$(now_iso -864000)" >> "$FB/cloud-route.jsonl"
seal; out="$(lib)"
check "K12 a cloud brief named by a route row of the last 7 days stays (top-level path)" yes "$(yn has_keep cloud-brief-PROJ-7.md K12)"
check "K12 and one recorded under the folder path stays (basename match)" yes "$(yn has_keep cloud-briefs/cloud-brief-PROJ-9.md K12)"
check "K12 a brief whose route row is 10 days old reports MOVE" yes "$(yn has_move cloud-brief-PROJ-8.md)"
fresh; mk cloud-brief-PROJ-7.md 8h; printf 'garbage\n' > "$FB/cloud-route.jsonl"; setat 2026-01-01 "$FB/cloud-route.jsonl"; seal; out="$(lib)"
check "a malformed cloud-route row keeps every cloud brief" yes "$(yn has_keep cloud-brief-PROJ-7.md K12)"
out="$(lib --apply)"
check "apply with a malformed cloud-route row: the brief stays" yes "$(here "$FB/cloud-brief-PROJ-7.md")"
fresh; mk cloud-brief-PROJ-7.md 8h; seal; out="$(lib)"
check "an absent cloud-route.jsonl pins nothing" yes "$(yn has_move cloud-brief-PROJ-7.md)"

printf 'launch\tlaunch-x\ncloud-brief\tbriefs-x\narchive\tarchive-x\n' > "$W/table.tsv"
fresh; mk launch-x/launch-N9.sh 8h; mk briefs-x/cloud-brief-PROJ-7.md 8h; mk launch/launch-N8.sh 8h; seal
out="$(HANDOVER_LAYOUT_TABLE="$W/table.tsv" lib --apply)"
check "a seeded table: the remapped launch folder is read and moved into archive-x" yes "$(here "$FB/archive-x/$YM8/launch-N9.sh")"
check "a seeded table: the remapped cloud-brief folder is read and moved" yes "$(here "$FB/archive-x/$YM8/cloud-brief-PROJ-7.md")"
check "a seeded table: the default launch/ folder is not read" yes "$(here "$FB/launch/launch-N8.sh")"
check "a seeded table: nothing lands in archive/" no "$(here "$FB/archive")"

fresh; mkd "PROJ-5-a-2026-01-01.md" 8h; mk launch-N9.sh 8h; mk launch-N8.sh 8h; mk N9-PR-BODY.md 8h
manifest "HIMMEL-nextleg-2026-01-01HA-z" "PROJ-5-a-2026-01-01.md" N9; setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json"; seal
out="$(lib --apply)"; MM="$FB/archive/$YM8"
check "a launcher joins a doc group by the label its fleet row carries" yes "$(here "$MM/launch-N9.sh")"
check "and the label's PR body text joins too" yes "$(here "$MM/N9-PR-BODY.md")"
check "a launcher with no fleet row moves alone" yes "$(here "$MM/launch-N8.sh")"
fresh; mkd "PROJ-5-a-2026-01-01.md" 8h; mkd "PROJ-5-b-2026-01-01.md" 8h; mk launch-N7.sh 8h
printf '{"schema":1,"workers":[{"doc":"%s/PROJ-5-a-2026-01-01.md","label":"N7"},{"doc":"%s/PROJ-5-b-2026-01-01.md","label":"N7"}]}\n' "$FB" "$FB" > "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json"
setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json"; ql_acquire "$FB/PROJ-5-b-2026-01-01.md"; seal; out="$(lib)"
check "a label shared with a live doc keeps its launcher" yes "$(yn has_keep launch-N7.sh K4)"
check "and the unpinned doc of that label still moves" yes "$(yn has_move PROJ-5-a-2026-01-01.md)"
fresh; mkd "PROJ-5-a-2026-01-01.md" 8h; mk launch-N9.sh 8h
manifest "HIMMEL-nextleg-2026-01-01HA-z" "PROJ-5-a-2026-01-01.md" N9; setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json"; seal
out="$(lib --apply)"; MM="$FB/archive/$YM8"
check "membership from the snapshot still joins the launcher after its chief's manifest moved" yes "$(here "$MM/launch-N9.sh")"
fresh; mkd "PROJ-5-a-2026-01-01.md" 8h; mk launch/launch-N1.sh 8h; mk launch/launch-N2.sh 8h
manifest "HIMMEL-nextleg-2026-01-01HA-z" "PROJ-5-a-2026-01-01.md" N1; manifest "HIMMEL-nextleg-2026-01-01HB-z" "PROJ-5-a-2026-01-01.md" N2
setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json" "$FB/HIMMEL-nextleg-2026-01-01HB-z.fleet.json"; ql_acquire "$FB/PROJ-5-a-2026-01-01.md"; seal; out="$(lib)"
check "a pinned doc carrying two fleet labels keeps the launcher of its first label (K4)" yes "$(yn has_keep launch/launch-N1.sh K4)"
check "a pinned doc carrying two fleet labels keeps the launcher of its second label (K4)" yes "$(yn has_keep launch/launch-N2.sh K4)"
fresh; mkd "PROJ-5-a-2026-01-01.md" 8h; mk launch/launch-N9.sh 8h; mkdir -p "$W/cit-empty"
manifest "HIMMEL-nextleg-2026-01-01HA-z" "PROJ-5-a-2026-01-01.md" N9; setage "$(secs 8h)" "$FB/HIMMEL-nextleg-2026-01-01HA-z.fleet.json"; seal
out="$(lib --require-cited "$W/cit-empty")"
check "with --require-cited an uncited doc stays: SKIP uncited" yes "$(yn has_line '^SKIP uncited ')"
check "with --require-cited the launcher of an uncited doc's label keeps K4" yes "$(yn has_keep launch/launch-N9.sh K4)"

fresh; mkd "$CH.md" 8h; mkd "$CH-HANDOFF.md" 8h; mk "$CH-DIGEST.md" 8h
printf '{"schema":1,"workers":[]}\n' > "$FB/$CH.fleet.json"
for s in .fleet.json.lock .fleet.json.next.lock .fleet.json.carried .fleet.moved.json .fleet.launchers.sha256 .board.json; do mk "$CH$s" 8h; done
setage "$(secs 8h)" "$FB/$CH.fleet.json"; seal
out="$(lib)"; check "an unpinned chief group past its 6-hour grace plans every member as MOVE" 10 "$(grep -c '^MOVE ' <<< "$out")"
lib --apply >/dev/null; MM="$FB/archive/$YM8"
check "an unpinned chief group past its 6-hour grace moves whole into archive/YYYY-MM/ with its lock file" 10 "$(find "$MM" -name "$CH*" | wc -l | tr -d ' ')"
check "and writes ten index rows" 10 "$(grep -c '^- ' "$MM/_index.md")"

mkhook() { LH_HOOK="$W/hook$FN.sh"; printf '#!/usr/bin/env bash\n%s\n' "$1" > "$LH_HOOK"; chmod +x "$LH_HOOK"; }
fresh; mkd "$D" 8h; seal
mkhook "[ \"\$2\" = 0 ] && mkdir -p '$FR/.locks/queue/$(slug_of "$D").lock'"
out="$(lib --apply)"
check "recheck: a lock taken between plan and move keeps the group" yes "$(here "$FB/$D")"
check "recheck: the group prints KEEP K1" yes "$(yn has_keep "$D" K1)"
fresh; mkd "$D" 8h; seal
printf '#!/usr/bin/env bash\nstamp="$(python3 -I -c '"'"'import time; print(time.strftime("%%Y%%m%%d%%H%%M", time.localtime(time.time() + 3600)))'"'"')"\nprintf '"'"'{"host":"h","handover":"%%s","fire-at":"%%s"}\\n'"'"' "$1" "$stamp" >> "$2/.locks/arms.jsonl"\n' > "$W/armadd.sh"
mkhook "[ \"\$2\" = 0 ] && bash '$W/armadd.sh' '$FB/$D' '$FR'"
out="$(lib --apply)"
check "recheck: an arm row written between plan and move keeps the group" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; mk "${D%.md}.out" 8h
mkhook "[ \"\$2\" = 0 ] && mkdir -p '$FR/.locks/queue/$(slug_of "$D").lock'"
out="$(lib --apply)"
check "recheck: an all-untracked group with a lock taken at index 0 is not renamed" yes "$(here "$FB/${D%.md}.out")"
fresh; mkd "$D" 8h; seal
mkhook "[ \"\$2\" = 0 ] && mkdir -p '$FR/.locks/queue/$(slug_of "$D").lock'"
mkdir -p "$W/no-test-mode"
if [ ! -d /proc ]; then
  cat > "$W/no-test-mode/python3" <<EOF
#!/usr/bin/env bash
[ "\${2:-}" = - ] || exec "$(command -v python3)" "\$@"
shift 2
exec "$(command -v python3)" -I -c '
import os, sys
listdir = os.listdir
os.listdir = lambda path=".": [] if path == "/proc" else listdir(path)
exec(compile(sys.stdin.read(), "librarian", "exec"), {"__name__": "__main__"})' "\$@"
EOF
  chmod +x "$W/no-test-mode/python3"
fi
out="$(env -u LIBRARIAN_TEST_MODE PATH="$W/no-test-mode:$PATH" LIBRARIAN_PRE_MOVE_HOOK="$LH_HOOK" HANDOVER_DIR="$FR" bash "$SUT" --root "$FR" --bucket "$FB" --sessions-dir "$NOSES" --mirror "$MIR" --apply 2>&1)"
check "the pre-move hook is ignored without LIBRARIAN_TEST_MODE" yes "$(here "$FB/archive/$YM8/$D")"

fresh; mkd "$D" 8h; setat 2026-06-15 "$FB/$D"; seal
mkhook "[ \"\$2\" = post ] && kill -9 \$PPID"
lib --apply >/dev/null; check "a killed run: the doc already moved into the old month folder" yes "$(here "$FB/archive/2026-06/$D")"
check "a killed run: no index row was written" no "$(here "$FB/archive/2026-06/_index.md")"
LH_HOOK=""; lib --apply >/dev/null
check "a run killed by the hook at point post leaves a recovered index row for each moved file on the next pass" yes "$(grep -q "$D | .* | recovered | " "$FB/archive/2026-06/_index.md" 2>/dev/null && echo yes || echo no)"

fresh; mkd "$D" 8h; mkd "${D%.md}-RESUME.md" 8h; seal; ql_acquire "$FB/$D"; out="$(lib)"
check "a RESUME doc follows its parent's group when the parent is pinned" yes "$(yn has_keep "${D%.md}-RESUME.md" K1)"

gitstub() {
  printf '0' > "$W/mvcount$FN"; LH_GIT="$W/gitstub$FN.sh"
  printf '#!/usr/bin/env bash\ncase " $* " in *" mv "*) n=$(( $(cat "%s") + 1 )); echo "$n" > "%s"; for f in %s; do [ "$f" = "$n" ] && { echo "stub: refused" >&2; exit 1; }; done ;; esac\nexec %q "$@"\n' "$W/mvcount$FN" "$W/mvcount$FN" "$1" "$REAL_GIT" > "$LH_GIT"
  chmod +x "$LH_GIT"
}
fresh; chief_fixture 8h yes; gitstub 2; out="$(lib --apply)"; rc=$?
check "K4 a chief move put back after a failed member move leaves its chief doc in place" yes "$(here "$FB/$CH.md")"
check "K4 and its workers in place, kept by K4" yes "$(yn has_keep "$W1" K4)"
check "K4 and its launchers kept by K4" yes "$(yn has_keep launch/launch-N1.sh K4)"
check "K4 a put-back that worked exits 1 for the failed move" 1 "$rc"
fresh; chief_fixture 8h yes; gitstub "2 3"; out="$(lib --apply)"; rc=$?
check "a failed put-back prints FAIL put-back" yes "$(yn has_line '^FAIL put-back ')"
check "a failed put-back exits 1" 1 "$rc"

fresh; mkd "$CH.md" 8h; mkd "$CH-HANDOFF.md" 8h; mk "$CH.fleet.json.lock" 8h; printf '{"schema":1,"workers":[]}\n' > "$FB/$CH.fleet.json"; setage "$(secs 8h)" "$FB/$CH.fleet.json"; seal
mkhook "[ \"\$2\" = 1 ] && { flock -n '$FB/$CH.fleet.json.lock' true && echo free > '$W/flock-probe$FN' || echo held > '$W/flock-probe$FN'; }"
lib --apply >/dev/null; MM="$FB/archive/$YM8"
check "the librarian holds the lock file's flock during its move" held "$(cat "$W/flock-probe$FN" 2>/dev/null)"
check "after the pass flock succeeds on the moved lock file" yes "$(flock -n "$MM/$CH.fleet.json.lock" true && echo yes || echo no)"

fresh; mkd "$D" 8h; seal; mkfifo "$W/p1.started" "$W/p1.go"; exec 9<>"$W/p1.started"
mkhook "if [ \"\$2\" = 0 ]; then exec 5<>'$W/p1.go'; exec 6<>'$W/p1.started'; echo started >&6; read -r -t 60 -u 5 _x; fi"
lib --apply > "$W/p1.out" 2>&1 & P1=$!
read -r -t 20 -u 9 _x; exec 9>&-
LH_HOOK=""; out="$(lib --apply)"; rc=$?
exec 7<>"$W/p1.go"; printf 'go\n' >&7; exec 7>&-; wait "$P1"
check "a second pass while one runs prints SKIP running" yes "$(yn has_line '^SKIP running')"
check "a second pass while one runs exits 0" 0 "$rc"

mkdir -p "$W/badlock"; REAL_PY="$(command -v python3)"
cat > "$W/badlock/python3" <<EOF
#!/usr/bin/env bash
[ "\${2:-}" = - ] || exec "$REAL_PY" "\$@"
shift 2
exec "$REAL_PY" -I -c '
import fcntl, sys
def bad(*a): raise OSError(9, "Bad file descriptor")
fcntl.flock = bad
exec(compile(sys.stdin.read(), "librarian", "exec"), {"__name__": "__main__"})' "\$@"
EOF
chmod +x "$W/badlock/python3"
fresh; mkd "$D" 8h; seal; mkdir -p "$FB/archive"; : > "$FB/archive/.librarian.lock"
for mode in "" --apply; do
  # shellcheck disable=SC2086  # an empty mode is no argument
  out="$(PATH="$W/badlock:$PATH" lib $mode)"; rc=$?
  check "a pass lock call that fails exits 1 (${mode:-dry run})" 1 "$rc"
  check "a pass lock call that fails is reported, not SKIP running (${mode:-dry run})" "yes no" "$(yn has_line '^FAIL lock .*Bad file descriptor') $(yn has_line '^SKIP running')"
done
check "a pass lock call that fails moves nothing" yes "$(here "$FB/$D")"

fresh; mkd "$D" 8h; seal; mkdir -p "$FB/archive" "$W/outside$FN"; ln -s "$W/outside$FN" "$FB/archive/$YM8"
out="$(lib --apply)"; rc=$?
check "an archive month folder that is a symlink is refused: the doc stays" yes "$(here "$FB/$D")"
check "and nothing lands outside the bucket" 0 "$(count_top "$W/outside$FN")"
check "and the refusal exits 1" 1 "$rc"
fresh; mkd "$D" 8h; seal; mkdir -p "$W/outside$FN"; ln -s "$W/outside$FN" "$FB/archive"
out="$(lib --apply)"; rc=$?
check "an archive folder that is a symlink stops the bucket pass: SKIP unreadable archive" yes "$(yn has_line '^SKIP unreadable archive')"
check "and the doc stays with nothing written outside the bucket" "yes 0" "$(here "$FB/$D") $(count_top "$W/outside$FN")"
check "and the pass exits 0" 0 "$rc"
fresh; mkd "$D" 8h; mk "${D%.md}.out" 8h; seal
printf '#!/usr/bin/env bash\ncase " $* " in *" ls-files "*) echo "stub: refused" >&2; exit 1 ;; esac\nexec %q "$@"\n' "$REAL_GIT" > "$W/gitls$FN.sh"; chmod +x "$W/gitls$FN.sh"; LH_GIT="$W/gitls$FN.sh"
out="$(lib --apply)"
check "a failed git ls-files prints SKIP unreadable git" yes "$(yn has_line '^SKIP unreadable git')"
check "and moves nothing: the doc stays" yes "$(here "$FB/$D")"
check "and the untracked side file is not renamed" yes "$(here "$FB/${D%.md}.out")"
fresh; mk cloud-briefs/cloud-brief-PROJ-7.md 8h; seal; mkdir -p "$FR/.locks/queue/u__himmel__cloud-briefs__cloud-brief-PROJ-7.lock"; out="$(lib)"
check "K1 a queue-locked brief under the cloud-briefs folder stays" yes "$(yn has_keep cloud-briefs/cloud-brief-PROJ-7.md K1)"
fresh; mkd "$D" 8h; seal
printf '{"host":"h","handover":5,"fire-at":"209901010000"}\n' > "$FR/.locks/arms.jsonl"; out="$(lib --apply)"
check "an arms row whose field has the wrong type is unreadable K2, not a traceback" yes "$(yn has_line '^SKIP unreadable K2')"
check "and the doc stays" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; mk wave-h.json 8h; mk wave-i.json 8h; seal; ql_acquire "$FB/$D"
printf '# t\n\nsee [w](wave-h.json#sec) and [x](wave-i.json?plain=1)\n- 10:00 LIVE — x\n' > "$FB/$D"; setage "$(secs 8h)" "$FB/$D"; out="$(lib)"
check "K11 a link with a fragment still pins its target" yes "$(yn has_keep wave-h.json K11)"
check "K11 a link with a query still pins its target" yes "$(yn has_keep wave-i.json K11)"
fresh; mkd "$D" 8h; mkd PROJ-5-ctl-2026-01-01.md 8h; seal
mkhook "[ \"\$2\" = 0 ] && mkdir -p '$FR/.locks/arms.jsonl'"
out="$(lib --apply)"
check "recheck: an arms file that becomes unreadable at index 0 keeps the group" yes "$(here "$FB/$D")"
check "recheck: an unreadable arms file keeps the other group too" yes "$(here "$FB/PROJ-5-ctl-2026-01-01.md")"
check "recheck: an unreadable arms file writes no index" no "$(here "$FB/archive/$YM8/_index.md")"
fresh; mkd "$D" 8h; seal
mkhook "[ \"\$2\" = 0 ] && mkdir -p '$FP/105/cmdline'"
out="$(lib --apply)"
check "recheck: a proc dir that turns unreadable at index 0 keeps the group" yes "$(here "$FB/$D")"
fresh; mkd "$D" 20m; seal; out="$(lib)"
check "LIBRARIAN_NOW control: a 20 minute old doc is kept by K6 on the real clock" yes "$(yn has_keep "$D" K6)"
LH_NOW="$(python3 -I -c 'import time; print(int(time.time()) + 7200)')"; out="$(lib)"
check "LIBRARIAN_NOW: the same doc reports MOVE when the clock is two hours later" yes "$(yn has_move "$D")"
fresh; mkd "$D" 8h; mkd PROJ-5-b-2026-01-01.md 8h; mkd PROJ-5-c-2026-01-01.md 10m; mkdir -p "$FB/keepdir"; seal
out="$(lib)"
check "dry run prints top-level: now=N projected=M (3 files + keepdir = 4 now; 2 moves, +3 new folders = 5)" "top-level: now=4 projected=5" "$(grep '^top-level: now=' <<< "$out")"
out="$(lib --apply)"
AFTER="$(count_top "$FB")"
check "--apply prints top-level: after= equal to a fresh count" "top-level: after=$AFTER" "$(grep '^top-level: after=' <<< "$out")"
check "and after equals the dry run's projection" 5 "$AFTER"

fresh; mkd "$D" 8h; seal; mkhook "[ \"\$2\" = 0 ] && : > '$FR/.git/index.lock'"
out="$(lib --apply)"; rc=$?; rm -f "$FR/.git/index.lock"
check "index.lock present before a group's first move is SKIP busy" yes "$(yn has_line '^SKIP busy ')"
check "index.lock present before a group's first move: rc 0" 0 "$rc"
check "index.lock present before a group's first move: nothing moved" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; mkd "${D%.md}-RESUME.md" 8h; seal
mkhook "[ \"\$2\" = 2 ] && { : > '$FR/.git/index.lock'; ( sleep 2; rm -f '$FR/.git/index.lock' ) >/dev/null 2>&1 & }"
out="$(lib --apply)"; rc=$?
check "index.lock appearing mid-group is waited out: rc 0" 0 "$rc"
check "index.lock appearing mid-group is waited out: the group moved whole" 2 "$(find "$FB/archive" -name "${D%.md}*" | wc -l | tr -d ' ')"
fresh; mkd "$D" 8h; mkd "${D%.md}-RESUME.md" 8h; seal; LH_WAIT=2
mkhook "[ \"\$2\" = 2 ] && { : > '$FR/.git/index.lock'; ( sleep 3; rm -f '$FR/.git/index.lock' ) >/dev/null 2>&1 & }"
out="$(lib --apply)"; rc=$?
check "index.lock held past the retry mid-group puts the group back and is SKIP busy" yes "$(yn has_line '^SKIP busy ')"
check "index.lock held past the retry mid-group: rc 0" 0 "$rc"
check "index.lock held past the retry mid-group: member 1 is back" yes "$(here "$FB/${D%.md}-RESUME.md")"
check "index.lock held past the retry mid-group: member 2 stayed" yes "$(here "$FB/$D")"
fresh; mkd "$D" 8h; mkd "${D%.md}-RESUME.md" 8h; seal; LH_WAIT=1
mkhook "[ \"\$2\" = 2 ] && : > '$FR/.git/index.lock'"
out="$(lib --apply)"; rc=$?; rm -f "$FR/.git/index.lock"
check "index.lock held past both waits prints FAIL put-back" yes "$(yn has_line '^FAIL put-back ')"
check "index.lock held past both waits exits 1" 1 "$rc"
fresh; mkd "$D" 8h; seal; mkhook "[ \"\$2\" = 0 ] && : > '$FR/.git/index.lock'"
lib --apply >/dev/null; rc=$?
check "index.lock contention leaves the source in place" yes "$(here "$FB/$D")"
check "index.lock contention leaves the index unchanged" no "$(here "$FB/archive/$YM8/_index.md")"
rm -f "$FR/.git/index.lock"; LH_HOOK=""; lib --apply >/dev/null
check "the next run moves the file once" yes "$(here "$FB/archive/$YM8/$D")"
check "and writes exactly one index row" 1 "$(grep -c '^- ' "$FB/archive/$YM8/_index.md")"

fresh
python3 -I - "$FB" <<'PYEOF'
import os, sys, time
b = sys.argv[1]
old = time.time() - 8 * 3600
for i in range(2000):
    p = os.path.join(b, "PROJ-5-big%04d-2026-01-01.md" % i)
    with open(p, "w") as fh:
        fh.write("# t\n\n- 10:00 LIVE — x\n")
    os.utime(p, (old, old))
for i in range(1000):
    p = os.path.join(b, "note%04d.txt" % i)
    with open(p, "w") as fh:
        fh.write("n\n")
    os.utime(p, (old, old))
PYEOF
seal; T0="$SECONDS"; out="$(lib)"; T1="$SECONDS"
check "a 3,000-file seeded bucket dry-runs within 5 minutes" yes "$([ $((T1 - T0)) -lt 300 ] && echo yes || echo no)"
echo "timing: dry run of 3,000 files took $((T1 - T0))s"
T0="$SECONDS"; lib --apply >/dev/null; APPLY_RC=$?; T1="$SECONDS"
check "a 3,000-file seeded bucket with 2,000 movable groups applies within 10 minutes" yes "$([ $((T1 - T0)) -lt 600 ] && echo yes || echo no)"
echo "timing: apply of 3,000 files took $((T1 - T0))s"
check "and the timed apply exits 0" 0 "$APPLY_RC"
check "and the bucket top level shrank" yes "$([ "$(count_top "$FB")" -lt 10 ] && echo yes || echo no)"

fresh
SX="$W/sx"; mkdir -p "$SX/2026/10" "$SX/2026/09" "$SX/2026/_hold" "$SX/_archive/2026/10" "$SX/outside" "$SX/2026/1x"
M60="$(ym 60)"; mkdir -p "$SX/_archive/$M60"
sx() { printf '# s\n' > "$SX/$1"; age "$2" "$SX/$1"; }
sx top-old.md 60; sx 2026/10/nested-old.md 60; sx 2026/09/other-old.md 61; sx 2026/10/nested-young.md 5
sx 2026/10/_skip.md 60; sx 2026/_hold/held.md 60; sx 2026/1x/bad.md 60; sx 2026/10/notes.txt 60
sx _archive/2026/10/archived.md 400; sx 2026/10/clash.md 60; sx "_archive/$M60/clash.md" 60
sx 2026/10/untracked.md 60; sx outside/escaped.md 60
sx 2026/10/locked.md 60; sx "2026/10/lock ed é.md" 60
mkdir -p "$SX/2026/08" "$SX/2026/07"; sx 2026/08/closed.md 60; sx 2026/07/halfopen.md 60; sx 2026/09/dup.md 60; sx 2026/10/dup.md 60
for lp in "$SX/2026/10/locked.md" "$SX/2026/10/lock ed é.md"; do
  mkdir -p "$FR/.locks/queue/$(bash "$QL" slugs "$FR" "$lp" | cut -f1).lock"
done
ln -s "$SX/outside" "$SX/2026/11"; ln -s "$SX/outside/escaped.md" "$SX/2026/10/link.md"
git -C "$SX" init -q . && git -C "$SX" add -A && git -C "$SX" reset -q -- 2026/10/untracked.md
git -C "$SX" -c user.email=t@t -c user.name=t commit -q -m seed
seal
sx_run() { LIBRARIAN_TEST_MODE=1 LIBRARIAN_HIMMEL_DIR="$HIM" LIBRARIAN_PROC_DIR="$FP" bash "${LH_SUT:-$SUT}" --root "$FR" --bucket "$FB" --sessions-dir "$SX" --mirror "$MIR" "$@"; }
slib() { sx_run "$@" 2>&1; }
tree_sum() {
  python3 -I -c '
import hashlib, os, sys
def fail(e):
    raise e
h = hashlib.sha256()
for dp, dn, fn in os.walk(sys.argv[1], onerror=fail):
    dn[:] = sorted(d for d in dn if d != ".git")
    for n in sorted(dn + fn):
        p = os.path.join(dp, n)
        st = os.lstat(p)
        h.update(("%s %o %d\n" % (p, st.st_mode, st.st_mtime_ns)).encode())
print(h.hexdigest())' "$SX" 2>/dev/null || echo snapshot-failed
}
T_BEFORE="$(tree_sum)"; check "session scan: the tree snapshot works" yes "$([ "$T_BEFORE" != snapshot-failed ] && echo yes || echo no)"; G_BEFORE="$(git -C "$SX" status --porcelain)"
chmod 000 "$SX/2026/08"; chmod 400 "$SX/2026/07"
out="$(slib)"; SX_RC=$?
chmod 755 "$SX/2026/08" "$SX/2026/07"
check "session scan: a dry run exits 0" 0 "$SX_RC"
check "session scan: an unreadable month folder is skipped and named" yes "$(grep -q "^SKIP unreadable $SX/2026/08" <<< "$out" && echo yes || echo no)"
check "session scan: a month folder that lists but cannot be searched skips its note and goes on" yes "$(grep -q "^SKIP unreadable $SX/2026/07/halfopen.md" <<< "$out" && echo yes || echo no)"
check "session scan: two notes with one name bound for one archive month: the first moves, the second clashes" 1 "$(grep -c "^SKIP clash .*/dup.md" <<< "$out")"
check "session scan: and the one that moves is listed once" 1 "$(grep -c "^MOVE .*/dup.md " <<< "$out")"
check "session scan: a dry run lists a note in a month folder" yes "$(grep -q "^MOVE $SX/2026/10/nested-old.md -> .* reason=session-aged" <<< "$out" && echo yes || echo no)"
check "session scan: a dry run lists a note in another month folder" yes "$(grep -q "^MOVE $SX/2026/09/other-old.md " <<< "$out" && echo yes || echo no)"
check "session scan: a dry run still lists the top-level note" yes "$(grep -q "^MOVE $SX/top-old.md " <<< "$out" && echo yes || echo no)"
check "session scan: a young nested note is not listed" 0 "$(grep -c 'nested-young' <<< "$out")"
check "session scan: _archive is not walked" 0 "$(grep -c 'archived.md' <<< "$out")"
check "session scan: an underscore folder is not walked" 0 "$(grep -c '_hold' <<< "$out")"
check "session scan: an underscore file is not listed" 0 "$(grep -c '_skip' <<< "$out")"
check "session scan: a folder that is not a two-digit month is not walked" 0 "$(grep -c '2026/1x' <<< "$out")"
check "session scan: a symlinked month folder is not followed" 0 "$(grep -c 'escaped' <<< "$out")"
check "session scan: a symlinked note is not listed" 0 "$(grep -c 'link.md' <<< "$out")"
check "session scan: a non-markdown file is not listed" 0 "$(grep -c 'notes.txt' <<< "$out")"
check "session scan: an untracked nested note is skipped" yes "$(grep -q "^SKIP untracked $SX/2026/10/untracked.md" <<< "$out" && echo yes || echo no)"
check "session scan: a note whose name is taken in the destination is a clash" yes "$(grep -q "^SKIP clash $SX/2026/10/clash.md" <<< "$out" && echo yes || echo no)"
check "session scan: a locked nested note is kept" 2 "$(grep -c "^SKIP locked $SX/2026/10/lock" <<< "$out")"
check "session scan: the summary counts session notes apart from handover files" yes "$(grep -q '^librarian: dry-run would-move=0 session-notes=4 ' <<< "$out" && echo yes || echo no)"
check "session scan: a dry run writes nothing" "$T_BEFORE" "$(tree_sum)"
check "session scan: a dry run leaves the index alone" "$G_BEFORE" "$(git -C "$SX" status --porcelain)"
SX_ERR="$(sx_run 2>&1 >/dev/null)"
check "session scan: the folder count is on stderr" yes "$(grep -q '^sessions: scanning 5 folders' <<< "$SX_ERR" && echo yes || echo no)"
check "session scan: and not on stdout" 0 "$(sx_run 2>/dev/null | grep -c '^sessions: scanning')"
slib --apply >/dev/null; SX_RC=$?
check "session scan apply: exits 0" 0 "$SX_RC"
check "session scan apply: a nested note moved to the archive month" yes "$(here "$SX/_archive/$M60/nested-old.md")"
check "session scan apply: it left its month folder" no "$(here "$SX/2026/10/nested-old.md")"
check "session scan apply: the clashing note stayed" yes "$(here "$SX/2026/10/clash.md")"
check "session scan apply: the symlinked month's note stayed" yes "$(here "$SX/outside/escaped.md")"
out="$(slib --apply)"; SX_RC=$?
check "session scan apply: a second apply exits 0" 0 "$SX_RC"
check "session scan apply: a second apply moves no session note" yes "$(grep -q '^librarian: apply moved=0 session-notes=0 ' <<< "$out" && echo yes || echo no)"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
