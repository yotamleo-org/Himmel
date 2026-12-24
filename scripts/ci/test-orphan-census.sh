#!/usr/bin/env bash
# Suite for scripts/ci/orphan-census.sh.
#
# Drives the CLASSIFIER against a canned process table via the
# ORPHAN_CENSUS_INPUT seam — no process is spawned, nothing is signalled. The
# ps enumerator is also exercised with stubbed tools. Nothing is signalled.
# The classifier rule is dead parent + himmel command line + old enough + not
# a merge-gate watcher.
#
# Usage: bash scripts/ci/test-orphan-census.sh
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

CENSUS="$(cd "$(dirname "$0")" && pwd)/orphan-census.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
FIX="$WORK/procs.txt"

HIM_ROOT=$(cd "$(dirname "$CENSUS")/../.." && pwd -P)
HIM_PRIMARY="${HIM_ROOT%/.claude/worktrees/*}"
mkdir -p "$WORK/bin" || exit 1
cat > "$WORK/bin/ps" <<'EOF' || exit 1
#!/bin/sh
case "$*" in
    '-ww -eo pid=,ppid=,pgid=,etime=,lstart=,args='|'-eo pid=,ppid=,pgid=,etime=,lstart=,args=')
        printf 'ps\n' >> "$CENSUS_ENUM_TRACE"
        printf '920001 1 920009 40:00 Fri Oct 30 12:00:00 2026 /usr/bin/bash %s/scripts/ci/test-posix-enumeration.sh\n' "$CENSUS_TEST_ROOT" ;;
    '-ww -eo pid=,comm='|'-eo pid=,comm=') printf '920001 bash\n      1 systemd\n' ;;
    -u*' -o pid=') printf '920001\n' ;;
    *) exit 2 ;;
esac
EOF
cat > "$WORK/bin/powershell" <<'EOF' || exit 1
#!/bin/sh
printf 'powershell\n' >> "$CENSUS_ENUM_TRACE"
printf '920002|1|920002|bash|2400|20261030120000|/usr/bin/bash %s/scripts/ci/test-wrong-enumerator.sh\n' "$CENSUS_TEST_ROOT"
EOF
chmod +x "$WORK/bin/ps" "$WORK/bin/powershell" || exit 1
ln -s powershell "$WORK/bin/powershell.exe" || exit 1
ln -s powershell "$WORK/bin/pwsh" || exit 1
for tool in ps powershell powershell.exe pwsh; do
    [ -x "$WORK/bin/$tool" ] && [ "$(PATH="$WORK/bin:$PATH" command -v "$tool")" = "$WORK/bin/$tool" ] || exit 1
done
out=$(
    unset ORPHAN_CENSUS_INPUT
    PATH="$WORK/bin:$PATH" CENSUS_ENUM_TRACE="$WORK/enumeration.trace" CENSUS_TEST_ROOT="$HIM_ROOT" bash "$CENSUS" --min-age 10 2>&1
); rc=$?
if [ "$rc" -eq 0 ] && grepq "$out" -E '^ +920001 +1 +2400s +ORPHAN'; then
    pass "ps enumerates with powershell on PATH"
else
    fail "ps not used with powershell on PATH: rc=$rc $out"
fi
if grep -qx ps "$WORK/enumeration.trace" && ! grep -q powershell "$WORK/enumeration.trace"; then
    pass "only ps was invoked"
else
    fail "PowerShell enumeration was invoked instead of ps"
fi
if [ "${1:-}" = --posix-defaults-only ]; then
    [ "$failures" -eq 0 ] || exit 1
    echo "ALL PASS (POSIX defaults)"
    exit 0
fi

# shellcheck disable=SC1003  # '\\' is tr's escape for one backslash, not a quote
HIM_WIN=$(printf '%s' "$HIM_ROOT" | sed -E 's#^/([a-zA-Z])/#\1:/#' | tr '/' '\\')

cat > "$WORK/procs.tmpl" <<'EOF'
1|0|1|bash|360000|20260101000000|/sbin/init
100|1|100|bash|3600|20260821030000|C:\Windows\System32\cmd.exe /c something
101|100|101|bash|2400|20260821031000|/usr/bin/bash @ROOT@/scripts/handover/test-arm-resume.sh
201|999|201|bash|2400|20260821031500|/usr/bin/bash @ROOT@/scripts/cr/test-critic-panel.sh
202|998|202|bash|2400|20260821031600|/usr/bin/bash @ROOT@/scripts/probe-check-ci-escalate.sh
203|997|203|bash|2400|20260821031700|/usr/bin/bash @ROOT@/scripts/check-ci.sh --watch 1779
204|996|204|bash|120|20260821035800|/usr/bin/bash @ROOT@/scripts/ci/test-run-shell-tests.sh
205|995|205|bash|2400|20260821031800|C:\Program Files\Some\updater.exe --quiet
206|1|206|bash|2400|20260821031900|/usr/bin/bash @ROOT@/scripts/ci/test-suite-concurrency.sh
EOF
while IFS= read -r line; do
    printf '%s\n' "${line//@ROOT@/$HIM_ROOT}"
done < "$WORK/procs.tmpl" > "$FIX"
HIM_UPPER=$(printf '%s' "$HIM_ROOT" | tr '[:lower:]' '[:upper:]')
{
    printf '207|994|207|bash|2400|20260821032000|C:\\Windows\\bash.exe %s\\scripts\\cr\\test-cr-scores.sh\n' "$HIM_WIN"
    printf '208|993|208|bash|2400|20260821032100|/usr/bin/bash /c/elsewhere/not-himmel/scripts/cr/test-critic-panel.sh\n'
    printf '209|992|209|bash|2400|20260821032200|/usr/bin/bash /c/elsewhere/not-himmel/scripts/ci/test-x.sh --repo %s\n' "$HIM_ROOT"
    printf '210|991|210|bash|2400|20260821032300|/usr/bin/bash %s/scripts/cr/test-critic-panel.sh\n' "$HIM_UPPER"
    printf '211|990|211|bash|2400|20260821032400|/usr/bin/bash --config %s/x.json /c/elsewhere/not-himmel/scripts/ci/test-x.sh\n' "$HIM_ROOT"
    printf '212|989|212|bash|2400|20260821032500|/usr/bin/bash -c cd %s && bash scripts/ci/test-suite-box.sh\n' "$HIM_ROOT"
    printf '213|988|213|bash|2400|20260821032600|/usr/bin/foreign-tool --repo %s --script scripts/ci/test-x.sh\n' "$HIM_ROOT"
    printf '214|987|214|bash|2400|20260821032700|/usr/bin/bash %s/scripts/Check-CI.sh --watch 1779\n' "$HIM_ROOT"
    printf '215|986|215|bash|2400|20260821032800|/usr/bin/bash /jail%s/scripts/ci/test-x.sh\n' "$HIM_ROOT"
    printf '216|985|216|bash|2400|20260821032900|/usr/bin/bash -c cd %s && bash scripts/ci/test-primary-shape.sh\n' "$HIM_PRIMARY"
    printf '217|984|217|bash|2400|20260821033000|/usr/bin/bash %s-old/scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '218|983|218|bash|2400|20260821033100|/usr/bin/bash -c cd %s && cd /foreign && bash scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '219|982|219|bash|2400|20260821033200|/usr/bin/vim %s/scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '220|981|220|bash|2400|20260821033300|/usr/bin/bash -x %s/scripts/ci/test-y.sh\n' "$HIM_PRIMARY"
    printf '221|980|221|bash|2400|20260821033400|/usr/bin/supervisor --cmd bash %s/scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '222|979|222|bash|2400|20260821033500|"/opt/Shell Tools/bin/bash" "%s/scripts/ci/test-q.sh"\n' "$HIM_PRIMARY"
    printf '223|978|223|bash|2400|20260821033600|/usr/bin/bash -c cd %s && echo bash scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '224|977|224|bash|2400|20260821033700|/usr/bin/bash --noprofile -o pipefail %s/scripts/ci/test-n.sh\n' "$HIM_PRIMARY"
    printf '225|976|225|bash|2400|20260821033800|/usr/bin/bash %s/scripts/ci/test-w.sh --after /c/x/scripts/check-ci.sh\n' "$HIM_PRIMARY"
    printf '226|975|226|bash|2400|20260821033900|/usr/bin/bash -c cd %s/../foreign && bash scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '227|974|227|bash|2400|20260821034000|/usr/bin/bash %s/scripts/../../foreign/test-x.sh\n' "$HIM_PRIMARY"
    printf '228|973|228|bash|2400|20260821034100|/usr/bin/bash -c echo bash %s/scripts/ci/test-x.sh; sleep 1000\n' "$HIM_PRIMARY"
    printf '229|972|229|bash|2400|20260821034200|/usr/bin/bash -c cd /srv && bash %s/scripts/ci/test-abs.sh\n' "$HIM_PRIMARY"
    printf '230|971|230|bash|2400|20260821034300|/usr/bin/bash -c read %s/scripts/ci/test-x.sh\n' "$HIM_PRIMARY"
    printf '231|970|231|bash|2400|20260821034400|/usr/bin/bash %s/scripts/ci/test-worker.sh.bak\n' "$HIM_PRIMARY"
} >> "$FIX"

echo "test-orphan-census.sh"

echo "== Case A: classification =="
out=$(ORPHAN_CENSUS_INPUT="$FIX" bash "$CENSUS" --min-age 10 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "rc=0"; else fail "rc=$rc"; fi
if grepq "$out" -E '^ +201 +999 +2400s +ORPHAN'; then pass "201 classified ORPHAN"; else fail "201 not ORPHAN: $out"; fi
if grepq "$out" -E '^ +202 +998 +2400s +ORPHAN'; then pass "202 (probe) classified ORPHAN"; else fail "202 not ORPHAN: $out"; fi
if grepq "$out" -E '^ +203 +997 +2400s +WATCHER'; then pass "203 classified WATCHER, not ORPHAN"; else fail "203 not WATCHER: $out"; fi
if grepq "$out" -E '^ +101 '; then fail "101 listed though its parent is alive"; else pass "101 excluded — parent alive"; fi
if grepq "$out" -E '^ +204 '; then fail "204 listed though it is younger than --min-age"; else pass "204 excluded — too young"; fi
if grepq "$out" -E '^ +205 '; then fail "205 listed though it is not a himmel process"; else pass "205 excluded — not a himmel command line"; fi
if grepq "$out" -E '^ +206 +1 +2400s +ORPHAN'; then
    pass "206 reparented to a LIVE init is still an ORPHAN (POSIX shape)"
else
    fail "206 not ORPHAN — the live-ppid check swallowed the POSIX orphan: $out"
fi
if grepq "$out" -E '^ +207 '; then
    fail "207 listed — a Windows command line is not a POSIX invocation: $out"
else
    pass "207 excluded — Windows paths are not normalised"
fi
if grepq "$out" -E '^ +208 '; then
    fail "208 listed — a same-layout FOREIGN repo was claimed as ours: $out"
else
    pass "208 excluded — outside this himmel checkout (root anchor)"
fi
if grepq "$out" -E '^ +209 '; then
    fail "209 listed — a foreign suite that only NAMES this checkout was claimed: $out"
else
    pass "209 excluded — the root must PREFIX the script path, not just appear on the line"
fi
if grepq "$out" -E '^ +210 '; then
    fail "210 listed — the checkout path was case-folded outside Windows: $out"
else
    pass "210 excluded — case-sensitive root match off Windows"
fi
if grepq "$out" -E '^ +211 '; then
    fail "211 listed — a foreign absolute script after the root was claimed: $out"
else
    pass "211 excluded — order alone does not claim a foreign absolute script"
fi
if grepq "$out" -E '^ +212 +989 +2400s +ORPHAN'; then
    pass "212 claimed — cd <root> && bash scripts/... is the live shape"
else
    fail "212 not ORPHAN — the relative-to-cwd shape is not claimed: $out"
fi
if grepq "$out" -E '^ +213 '; then
    fail "213 listed — a foreign tool that only PASSES this root was claimed: $out"
else
    pass "213 excluded — the relative branch needs a cd INTO the root"
fi
if grepq "$out" -E '^ +214 +[0-9]+ +[0-9]+s +ORPHAN'; then
    fail "214 is a watcher spelled in another case and landed in the reap list: $out"
else
    pass "214 never classified ORPHAN off Windows (case-sensitive claim)"
fi
if grepq "$out" -E '^ +215 '; then
    fail "215 listed — the root matched MID-PATH inside a foreign one: $out"
else
    pass "215 excluded — the root must start a path token"
fi
if grepq "$out" -E '^ +216 +985 +2400s +ORPHAN'; then
    pass "216 claimed — cd into the PRIMARY root, no trailing slash on the line"
else
    fail "216 not ORPHAN — a root followed by whitespace is not matched: $out"
fi
if grepq "$out" -E '^ +217 '; then
    fail "217 listed — a sibling checkout sharing the root prefix was claimed: $out"
else
    pass "217 excluded — the root must end at a path boundary"
fi
if grepq "$out" -E '^ +218 '; then
    fail "218 listed — an intervening cd to a foreign dir still claimed the script: $out"
else
    pass "218 excluded — the relative search stops at the next cd"
fi
if grepq "$out" -E '^ +219 '; then
    fail "219 listed — an editor holding a suite file open was claimed: $out"
else
    pass "219 excluded — an interpreter must precede the script"
fi
if grepq "$out" -E '^ +220 +981 +2400s +ORPHAN'; then
    pass "220 claimed — bash -x <script> is still a suite process"
else
    fail "220 not ORPHAN — an interpreter flag broke the match: $out"
fi
if grepq "$out" -E '^ +221 '; then
    fail "221 listed — a supervisor DESCRIBING the invocation was claimed: $out"
else
    pass "221 excluded — argv[0] must be an interpreter (or the script itself)"
fi
if grepq "$out" -E '^ +222 +979 +2400s +ORPHAN'; then
    pass "222 claimed — quoted interpreter with a space in its path, quoted script"
else
    fail "222 not ORPHAN — the quoted POSIX interpreter is missed: $out"
fi
if grepq "$out" -E '^ +223 '; then
    fail "223 listed — an ECHOED invocation was taken for a real one: $out"
else
    pass "223 excluded — only shell glue may precede the interpreter"
fi
if grepq "$out" -E '^ +224 +977 +2400s +ORPHAN'; then
    pass "224 claimed — long options and value-carrying flags"
else
    fail "224 not ORPHAN — bash --noprofile / -o pipefail is dropped: $out"
fi
if grepq "$out" -E '^ +225 +976 +2400s +ORPHAN'; then
    pass "225 ORPHAN — a watcher named in the ARGUMENTS does not relabel the suite"
else
    fail "225 not ORPHAN — mislabelled from the whole command line: $out"
fi
for p in 226 227; do
    if grepq "$out" -E "^ +$p "; then
        fail "$p listed — a .. component walked out of the checkout: $out"
    else
        pass "$p excluded — .. in the path after the root disqualifies it"
    fi
done
if grepq "$out" -E '^ +228 '; then
    fail "228 listed — a shell PRINTING the invocation was claimed: $out"
else
    pass "228 excluded — an interpreter preceded by a bare word is not running it"
fi
if grepq "$out" -E '^ +229 +972 +2400s +ORPHAN'; then
    pass "229 claimed — interpreter reached after a command separator"
else
    fail "229 not ORPHAN — a non-argv[0] interpreter is rejected outright: $out"
fi
if grepq "$out" -E '^ +230 '; then
    fail "230 listed — a path that is only \$0 to bash -c was claimed: $out"
else
    pass "230 excluded — -c makes the following words a command string, not a script"
fi
if grepq "$out" -E '^ +231 '; then
    fail "231 listed — a .sh.bak file matched the script pattern: $out"
else
    pass "231 excluded — the script name must end at a token boundary"
fi
if grepq "$out" -F 'SUMMARY orphans=10 watchers=1 sessions=0 young-skipped=1 scanned=34'; then
    pass "summary counts match"
else
    fail "summary wrong: $out"
fi
if grepq "$out" -F 'read-only'; then pass "default run advertises itself as read-only"; else fail "missing the read-only notice"; fi
if grepq "$out" -F 'source=fixture'; then pass "reports the fixture source"; else fail "did not report source=fixture"; fi

echo "== Case B: --min-age moves the young cut =="
out=$(ORPHAN_CENSUS_INPUT="$FIX" bash "$CENSUS" --min-age 1 2>&1)
if grepq "$out" -E '^ +204 +996 +120s +ORPHAN'; then
    pass "204 becomes an ORPHAN at --min-age 1"
else
    fail "204 still excluded at --min-age 1: $out"
fi

echo "== Case C: usage =="
ORPHAN_CENSUS_INPUT="$FIX" bash "$CENSUS" --min-age nope >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "non-numeric --min-age rc=2"; else fail "non-numeric --min-age rc=$rc"; fi
bash "$CENSUS" --nope >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "unknown flag rc=2"; else fail "unknown flag rc=$rc"; fi
ORPHAN_CENSUS_INPUT="$WORK/does-not-exist" bash "$CENSUS" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "unreadable fixture rc=2"; else fail "unreadable fixture rc=$rc"; fi
bash "$CENSUS" --help >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ]; then pass "--help rc=0"; else fail "--help rc=$rc (help is not a usage error)"; fi

echo "== Case D: --reap refuses the fixture seam =="
out=$(ORPHAN_CENSUS_INPUT="$FIX" bash "$CENSUS" --reap 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "--reap with ORPHAN_CENSUS_INPUT rc=2"; else fail "--reap with fixture rc=$rc (expected 2)"; fi
if grepq "$out" -F 'refusing --reap with ORPHAN_CENSUS_INPUT'; then pass "refusal names the reason"; else fail "refusal message wrong: $out"; fi
if grepq "$out" -F 'signalled'; then fail "--reap signalled a fixture PID"; else pass "nothing was signalled"; fi

echo "== Case E: SESSION class and its negative controls =="
SNAP=/home/u/.claude/shell-snapshots
cat > "$WORK/sess.txt" <<EOF
1|0|1|systemd|360000|20260101000000|/sbin/init
400|1|400|systemd|360000|20260101000100|/usr/lib/systemd/systemd --user
501|400|501|bash|2400|20261201000000|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-abcd.sh && eval 'sleep 99'
502|400|502|zsh|2400|20261201000100|/usr/bin/zsh -c -l source $SNAP/snapshot-zsh-1700-efgh.sh && eval 'sleep 98'
510|501|501|bash|2400|20261201000200|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-abcd.sh && eval 'sleep 97'
520|400|520|bash|2400|20261201000300|/usr/bin/bash /home/u/.config/work/run.sh
530|400|530|bash|120|20261201000400|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-young.sh && eval 'sleep 96'
540|999|540|bash|2400|20261201000500|/usr/bin/bash $HIM_ROOT/scripts/merge-on-green.sh --pr 1
550|400|550|vim|2400|20261201000600|/usr/bin/vim $SNAP/snapshot-bash-1-x.sh
600|601|600|bash|2400|20261201000700|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-live.sh && eval 'sleep 95'
601|1|601|claude|360000|20261201000800|/home/u/.local/bin/claude
610|611|610|bash|2400|20261201000900|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-node.sh && eval 'sleep 94'
611|1|611|node|360000|20261201001000|node /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js
620|621|620|bash|2400|20261201001100|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-app.sh && eval 'sleep 93'
621|1|621|node|360000|20261201001200|node /opt/app/server.js
560|400|560|bash|2400|20261201001300|/usr/bin/bash -c -l source $SNAP/snapshot-bash-123-abc.sh && eval '$HIM_ROOT/scripts/merge-on-green.sh --pr 777'
630|631|630|bash|2400|20261201001400|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-sdk.sh && eval 'sleep 92'
631|1|631|node|360000|20261201001500|node /opt/t3/node_modules/@anthropic-ai/claude-agent-sdk/cli.js
640|641|640|bash|2400|20261201001600|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-wrap.sh && eval 'sleep 91'
641|601|641|bwrap|2400|20261201001700|/usr/bin/bwrap --bind / / --die-with-parent sleep 91
650|651|650|bash|2400|20261201002000|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-native.sh && eval 'sleep 89'
651|1|651|2.1.112|360000|20261201002100|/home/u/.local/share/claude/versions/2.1.112 --resume
565|400|565|bash|2400|20261201001800|/usr/bin/bash -c -l source $SNAP/snapshot-bash-1700-grp.sh && eval 'sleep 90'
566|565|565|bash|2400|20261201001900|/usr/bin/bash $HIM_ROOT/scripts/merge-on-green.sh --pr 888
660|400|660|zsh|2400|20261201002200|/usr/bin/zsh -c source $SNAP/snapshot-zsh-ytltxjgburvw.sh 2>/dev/null || true && eval 'sleep 88'
670|400|670|bash|2400|20261201002300|/usr/bin/bash -c source $SNAP/snapshot-bash-ytltxjgburvw.shx && eval 'sleep 87'
680|681|680|bash|2400|20261201002400|/usr/bin/bash -c source $SNAP/snapshot-bash-1700-bun.sh && eval 'sleep 86'
681|1|681|bun|360000|20261201002500|bun /opt/t3/node_modules/@anthropic-ai/claude-code/cli.js
690|691|690|bash|2400|20261201002600|/usr/bin/bash -c source $SNAP/snapshot-bash-1700-electron.sh && eval 'sleep 85'
691|1|691|electron|360000|20261201002700|/opt/app/electron /opt/app/node_modules/@anthropic-ai/claude-agent-sdk/cli.js
EOF
out=$(ORPHAN_CENSUS_INPUT="$WORK/sess.txt" bash "$CENSUS" --min-age 10 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "SESSION fixture rc=0"; else fail "SESSION fixture rc=$rc"; fi
if grepq "$out" -E '^ +501 +400 +2400s +SESSION'; then pass "501 SESSION — marker root under systemd --user, pid==pgid (RED on main)"; else fail "501 not SESSION: $out"; fi
if grepq "$out" -E '^ +502 +400 +2400s +SESSION'; then pass "502 SESSION — zsh marker root"; else fail "502 not SESSION: $out"; fi
if grepq "$out" -E '^ +660 +400 +2400s +SESSION'; then pass "660 SESSION — current snapshot name with no digit prefix"; else fail "660 not SESSION: $out"; fi
if grepq "$out" -E '^ +670 '; then fail "670 listed — the snapshot name must end at .sh: $out"; else pass "670 excluded — not a .sh snapshot"; fi
for p in 510 520 530 540 550 600 610; do
    if grepq "$out" -E "^ +$p .* SESSION "; then fail "$p claimed as SESSION: $out"; else pass "$p not SESSION"; fi
done
if grepq "$out" -E '^ +600 '; then fail "600 listed — a live claude parent owns it: $out"; else pass "600 excluded — parent comm is claude"; fi
if grepq "$out" -E '^ +610 '; then fail "610 listed — a node-hosted claude parent owns it: $out"; else pass "610 excluded — parent is node running claude-code"; fi
if grepq "$out" -E '^ +620 +621 +2400s +SESSION'; then pass "620 SESSION — parent is an unrelated node process"; else fail "620 not SESSION: $out"; fi
if grepq "$out" -E '^ +510 '; then fail "510 listed — nested marker shell (pgid != pid): $out"; else pass "510 excluded — pgid != pid"; fi
if grepq "$out" -E '^ +520 '; then fail "520 listed — no marker: $out"; else pass "520 excluded — service bash with no marker"; fi
if grepq "$out" -E '^ +530 '; then fail "530 listed though young: $out"; else pass "530 excluded — younger than --min-age"; fi
if grepq "$out" -E '^ +540 +999 +2400s +WATCHER'; then pass "540 stays WATCHER in its own pgid"; else fail "540 not WATCHER: $out"; fi
if grepq "$out" -E '^ +550 '; then fail "550 listed — an editor naming a snapshot was claimed: $out"; else pass "550 excluded — argv[0] must be a shell"; fi
if grepq "$out" -E '^ +560 +400 +2400s +WATCHER'; then pass "560 stays WATCHER — a snapshot shell running merge-on-green is never reapable"; else fail "560 not WATCHER: $out"; fi
if grepq "$out" -E '^ +560 .* SESSION '; then fail "560 claimed as SESSION: $out"; else pass "560 not SESSION"; fi
if grepq "$out" -E '^ +565 +400 +2400s +WATCHER'; then pass "565 stays WATCHER — a watcher child in its process group makes the group non-reapable"; else fail "565 not WATCHER: $out"; fi
if grepq "$out" -E '^ +565 .* SESSION '; then fail "565 claimed as SESSION though its group holds a watcher: $out"; else pass "565 not SESSION"; fi
if grepq "$out" -E '^ +630 '; then fail "630 listed — a claude-agent-sdk node parent owns it: $out"; else pass "630 excluded — parent is node running @anthropic-ai/claude-agent-sdk"; fi
if grepq "$out" -E '^ +650 '; then fail "650 listed — a native-version claude parent owns it: $out"; else pass "650 excluded — parent is a native claude binary under .local/share/claude/versions"; fi
if grepq "$out" -E '^ +640 '; then fail "640 listed — a wrapper under a live claude owns it: $out"; else pass "640 excluded — grandparent is claude, parent is a wrapper"; fi
if grepq "$out" -E '^ +680 '; then fail "680 listed — a bun-hosted claude parent owns it: $out"; else pass "680 excluded — parent is bun running claude-code"; fi
if grepq "$out" -E '^ +690 '; then fail "690 listed — an electron-hosted claude parent owns it: $out"; else pass "690 excluded — parent is electron running claude-agent-sdk"; fi
if grepq "$out" -F 'SUMMARY orphans=0 watchers=3 sessions=4 young-skipped=1 scanned=30'; then pass "SESSION summary counts match"; else fail "SESSION summary wrong: $out"; fi
out=$(ORPHAN_CENSUS_INPUT="$WORK/sess.txt" bash "$CENSUS" --min-age 1 2>&1)
if grepq "$out" -E '^ +530 +400 +120s +SESSION'; then pass "530 becomes SESSION at --min-age 1"; else fail "530 still excluded at --min-age 1: $out"; fi

echo "== Case F: live SESSION cgroup + --reap signals only the orphaned group =="
if ! command -v setsid >/dev/null 2>&1 || ! [ -r /proc/self/cgroup ]; then
    echo "  SKIP  needs setsid and /proc (Linux)"
else
    REAL_PS=$(command -v ps)
    ln -s "$(command -v bash)" "$WORK/claude" || exit 1
    ln -s "$(command -v bash)" "$WORK/node" || exit 1
    ln -s "$(command -v bash)" "$WORK/bun" || exit 1
    mkdir -p "$WORK/bin2" "$WORK/cg/app.slice/t3code-claude-dead.scope" "$WORK/cg/app.slice/himmel-fleet-live.scope" \
        "$WORK/cg/app.slice/himmel-fleet-nodelive.scope" "$WORK/cg/app.slice/himmel-fleet-sdklive.scope" \
        "$WORK/cg/app.slice/himmel-fleet-bunlive.scope" || exit 1
    trap '[ -n "${nparent:-}" ] && pkill -P "$nparent" 2>/dev/null; [ -n "${sparent:-}" ] && pkill -P "$sparent" 2>/dev/null; [ -n "${uparent:-}" ] && { pkill -P "$uparent" 2>/dev/null; kill "$uparent" 2>/dev/null; }; [ -n "${gpid:-}" ] && pkill -P "$gpid" 2>/dev/null; kill "${vpid:-}" "${vchild:-}" "${bpid:-}" "${fpid:-}" "${cpid:-}" "${cparent:-}" "${nparent:-}" "${sparent:-}" "${wparent:-}" "${wpid:-}" "${gpid:-}" "${xpid:-}" 2>/dev/null; rm -rf "$WORK"' EXIT
    cat > "$WORK/bin2/ps" <<'EOF'
#!/bin/sh
case "$*" in
    '-ww -eo pid=,comm=') cat "$STUB_COMMS" ;;
    -u*' -o pid=') cat "$STUB_OWN" ;;
    '-ww -eo pid=,ppid=,pgid=,etime=,lstart=,args=') cat "$STUB_TABLE" ;;
    "-o ppid= -p ${STUB_VANISH_PID:-x}") echo 999999 ;;
    *) exec "$REAL_PS" "$@" ;;
esac
EOF
    chmod +x "$WORK/bin2/ps" || exit 1
    export REAL_PS
    waitfile() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; [ -s "$1" ]; }
    alive() { local st; st=$("$REAL_PS" -o stat= -p "$1" 2>/dev/null | tr -d ' '); [ -n "$st" ] && [ "${st#Z}" = "$st" ]; }
    # shellcheck disable=SC2016
    ( setsid bash -c 'echo $$ > "$2"; sleep 300 & echo $! > "$1"; wait' _ "$WORK/v.child" "$WORK/v.pid" & )
    setsid sleep 300 & bpid=$!
    setsid sleep 300 & fpid=$!
    # shellcheck disable=SC2016
    "$WORK/claude" -c 'setsid bash -c "echo \$\$ > \"\$1\"; sleep 300" _ "$1" & wait' _ "$WORK/c.pid" & cparent=$!
    "$WORK/node" -c 'sleep 300 & wait' _ /usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js & nparent=$!
    "$WORK/node" -c 'sleep 300 & wait' _ /opt/t3/node_modules/@anthropic-ai/claude-agent-sdk/cli.js & sparent=$!
    "$WORK/bun" -c 'sleep 300 & wait' _ /opt/t3/node_modules/@anthropic-ai/claude-code/cli.js & uparent=$!
    cat > "$WORK/wrap.sh" <<'EOS'
setsid bash -c 'echo $$ > "$1"; sleep 300' _ "$1" & wait
EOS
    # shellcheck disable=SC2016
    "$WORK/claude" -c 'bash "$1" "$2" & wait' _ "$WORK/wrap.sh" "$WORK/w.pid" & wparent=$!
    if ! { waitfile "$WORK/v.child" && waitfile "$WORK/v.pid" && waitfile "$WORK/c.pid" && waitfile "$WORK/w.pid"; }; then fail "live fixtures did not start"; exit 1; fi
    printf '#!/bin/bash\nsleep 300 & wait\n' > "$WORK/merge-on-green.sh"
    ( setsid bash "$WORK/merge-on-green.sh" & echo $! > "$WORK/g.pid" ) &
    ( setsid sleep 300 & echo $! > "$WORK/x.pid" ) &
    if ! { waitfile "$WORK/g.pid" && waitfile "$WORK/x.pid"; }; then fail "watcher fixtures did not start"; exit 1; fi
    gpid=$(cat "$WORK/g.pid"); xpid=$(cat "$WORK/x.pid")
    export STUB_VANISH_PID=$xpid
    vpid=$(cat "$WORK/v.pid"); cpid=$(cat "$WORK/c.pid"); vchild=$(cat "$WORK/v.child"); wpid=$(cat "$WORK/w.pid")
    lstart_of() { "$REAL_PS" -o lstart= -p "$1"; }
    row() { printf '%s %s %s 40:00 %s /usr/bin/bash -c source %s/snapshot-bash-1-x.sh\n' "$1" "$2" "$1" "$3" "$SNAP"; }
    {
        row "$vpid" "$$" "$(lstart_of "$vpid")"
        row "$bpid" "$$" "Mon Jan  1 00:00:00 2001"
        row "$fpid" "$$" "$(lstart_of "$fpid")"
        row "$cpid" "$$" "$(lstart_of "$cpid")"
        row "$wpid" "$$" "$(lstart_of "$wpid")"
        row "$gpid" "$$" "$(lstart_of "$gpid")"
        row "$xpid" "$$" "$(lstart_of "$xpid")"
    } > "$WORK/stub.table"
    printf '%s systemd\n%s bash\n' "$$" "$vpid" > "$WORK/stub.comms"
    printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$vpid" "$bpid" "$cpid" "$wpid" "$gpid" "$xpid" > "$WORK/stub.own"
    echo "$sparent" > "$WORK/cg/app.slice/himmel-fleet-sdklive.scope/cgroup.procs"
    echo "$vchild" > "$WORK/cg/app.slice/t3code-claude-dead.scope/cgroup.procs"
    echo "$cparent" > "$WORK/cg/app.slice/himmel-fleet-live.scope/cgroup.procs"
    echo "$nparent" > "$WORK/cg/app.slice/himmel-fleet-nodelive.scope/cgroup.procs"
    echo "$uparent" > "$WORK/cg/app.slice/himmel-fleet-bunlive.scope/cgroup.procs"
    live_census() {
        PATH="$WORK/bin2:$PATH" STUB_COMMS="$WORK/stub.comms" STUB_OWN="$WORK/stub.own" STUB_TABLE="$WORK/stub.table" \
            ORPHAN_CENSUS_CGROUP_ROOT="$WORK/cg" bash "$CENSUS" "$@" 2>&1
    }
    out=$(live_census --min-age 10)
    if grepq "$out" -E "^ +$vpid +[0-9]+ +2400s +SESSION"; then pass "live victim classified SESSION"; else fail "live victim not SESSION: $out"; fi
    if grepq "$out" -E "^ +$fpid "; then fail "foreign-uid pid $fpid claimed: $out"; else pass "pid outside the current uid is not claimed"; fi
    vscope=$(sed -n 's#^0::.*/##p' "/proc/$vpid/cgroup" 2>/dev/null | head -n 1)
    if [ -z "$vscope" ]; then
        pass "runner cgroup has no scope segment; cgroup INFO line skipped (matches census)"
    elif grepq "$out" -E "INFO session $vpid cgroup=.+"; then pass "SESSION row prints its cgroup scope"; else fail "no cgroup scope for $vpid: $out"; fi
    if grepq "$out" -F "INFO dead-owner scope t3code-claude-dead.scope"; then pass "scope with no claude process listed as dead-owner INFO"; else fail "dead-owner scope missing: $out"; fi
    if grepq "$out" -F "himmel-fleet-live.scope"; then fail "a scope holding claude was listed as dead-owner: $out"; else pass "scope holding a claude process is not listed"; fi
    if grepq "$out" -F "himmel-fleet-nodelive.scope"; then fail "a scope holding a node-hosted claude was listed as dead-owner: $out"; else pass "scope holding node running claude-code is not listed"; fi
    if grepq "$out" -F "himmel-fleet-sdklive.scope"; then fail "a scope holding a claude-agent-sdk node was listed as dead-owner: $out"; else pass "scope holding node running claude-agent-sdk is not listed"; fi
    if grepq "$out" -F "himmel-fleet-bunlive.scope"; then fail "a scope holding a bun-hosted claude was listed as dead-owner: $out"; else pass "scope holding bun running claude-code is not listed"; fi
    if alive "$vpid" && alive "$vchild" && alive "$bpid" && alive "$fpid" && alive "$cpid" && alive "$wpid" && alive "$gpid" && alive "$xpid"; then pass "default run signalled nothing"; else fail "default run killed a process"; fi

    out=$(live_census --min-age 10 --reap --run-dir "$WORK/run-f")
    i=0; while { alive "$vpid" || alive "$vchild"; } && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    if ! alive "$vpid" && ! alive "$vchild"; then pass "--reap terminated the orphaned group (leader and child)"; else fail "orphaned group survived --reap: $out"; fi
    if grepq "$out" -F "signalled group $vpid"; then pass "--reap names the signalled group"; else fail "no signalled-group line: $out"; fi
    if alive "$bpid" && alive "$fpid"; then pass "--reap left other process groups alone"; else fail "--reap killed a bystander group"; fi
    if grepq "$out" -E "WARN $bpid was recycled .*not signalling"; then pass "recycled start time prints WARN ... recycled — not signalling"; else fail "recycled row not warned: $out"; fi
    if alive "$cpid" && grepq "$out" -E "WARN $cpid recycled .*claude.*not signalling"; then pass "a live claude parent found at reap time blocks the signal"; else fail "claude-parented group was reaped or not warned: $out"; fi
    if alive "$wpid" && grepq "$out" -E "WARN $wpid recycled .*claude.*not signalling"; then pass "a live claude GRANDPARENT behind a wrapper blocks the signal"; else fail "wrapper-parented group was reaped or not warned: $out"; fi
    if alive "$gpid" && grepq "$out" -E "WARN $gpid watcher in group $gpid .*not signalling"; then pass "a live watcher inside the group blocks the group signal"; else fail "watcher-holding group was reaped or not warned: $out"; fi
    if alive "$xpid" && grepq "$out" -E "WARN $xpid recycled .*ancestor.*not signalling"; then pass "an ancestor that vanishes mid-walk fails closed"; else fail "mid-walk ps miss did not fail closed: $out"; fi

    echo "== Case G: --reap meets the REAP contract =="
    leaders=""; l=""
    trap 'for l in $leaders; do kill -CONT -- "-$l" 2>/dev/null; kill -KILL -- "-$l" 2>/dev/null; done; [ -n "${nparent:-}" ] && pkill -P "$nparent" 2>/dev/null; [ -n "${sparent:-}" ] && pkill -P "$sparent" 2>/dev/null; [ -n "${uparent:-}" ] && { pkill -P "$uparent" 2>/dev/null; kill "$uparent" 2>/dev/null; }; [ -n "${gpid:-}" ] && pkill -P "$gpid" 2>/dev/null; kill "${vpid:-}" "${vchild:-}" "${bpid:-}" "${fpid:-}" "${cpid:-}" "${cparent:-}" "${nparent:-}" "${sparent:-}" "${wparent:-}" "${wpid:-}" "${gpid:-}" "${xpid:-}" "${orph:-}" 2>/dev/null; rm -rf "$WORK"' EXIT
    export STUB_VANISH_PID=none
    REAL_READLINK=$(command -v readlink); export REAL_READLINK
    cat > "$WORK/bin2/readlink" <<'EOF'
#!/bin/sh
[ "$1" = "/proc/${STUB_FLOOR_PID:-x}/exe" ] && { echo /usr/libexec/fake-agent; exit 0; }
exec "$REAL_READLINK" "$@"
EOF
    chmod +x "$WORK/bin2/readlink" || exit 1
    spawn() {
        printf '%s\n' "$3" > "$WORK/$1.sh"
        # shellcheck disable=SC2016
        ( setsid "$2" -c 'echo $$ > "$1"; . "$2"' _ "$WORK/$1.pid" "$WORK/$1.sh" >/dev/null 2>&1 & )
        waitfile "$WORK/$1.pid" || { fail "fixture $1 did not start"; exit 1; }
        leader=$(cat "$WORK/$1.pid"); leaders="$leaders $leader"
    }
    only() { row "$1" "$$" "$(lstart_of "$1")" > "$WORK/stub.table"; echo "$1" > "$WORK/stub.own"; }
    group_size() { "$REAL_PS" -eo pgid= | awk -v g="$1" '$1 == g' | wc -l | tr -d ' '; }
    wait_size() { local i=0; while [ "$(group_size "$1")" -lt "$2" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; }
    untouched() { local st; [ "$(group_size "$1")" -eq "$2" ] || return 1; st=$("$REAL_PS" -eo pgid=,stat= | awk -v g="$1" '$1 == g && $2 ~ /^[TZ]/'); [ -z "$st" ]; }

    spawn pair bash 'sleep 300 & wait'; pair=$leader; wait_size "$pair" 2
    spawn decoy bash 'sleep 300 & wait'; decoy=$leader; wait_size "$decoy" 2
    only "$pair"
    out=$(live_census --min-age 10 --run-dir "$WORK/run-list")
    if grepq "$out" -x 'selected=2' && [ "$(awk '{ print $3 }' "$WORK/run-list/reap-selection.txt" 2>/dev/null | sort -u)" = "$pair" ]; then pass "list mode prints selected=2 and writes the selection file"; else fail "no list-mode selection: $out"; fi
    if untouched "$pair" 2; then pass "list mode signalled nothing"; else fail "list mode touched the group"; fi
    for cap in "--expect 1" "--expect 3" "--max 1"; do
        # shellcheck disable=SC2086
        out=$(live_census --min-age 10 --reap $cap --run-dir "$WORK/run-cap"); rc=$?
        if [ "$rc" -eq 2 ] && grepq "$out" -F 'selected=2' && grepq "$out" -F 'signalling nothing' && untouched "$pair" 2; then pass "--reap $cap on a selection of 2 exits 2 and signals nothing"; else fail "--reap $cap: rc=$rc $out"; fi
    done

    # shellcheck disable=SC2016
    spawn big bash 'i=0; while [ "$i" -lt 16 ]; do sleep 300 & i=$((i+1)); done; wait'; big=$leader; wait_size "$big" 17
    only "$big"
    out=$(HOME="$WORK/home" live_census --min-age 10 --reap); rc=$?
    if [ "$rc" -eq 2 ] && untouched "$big" 17; then pass "17 processes exceed the default cap of 16: nothing signalled"; else fail "default cap not enforced: rc=$rc $out"; fi

    ln -s "$(command -v bash)" "$WORK/sshd" || exit 1
    spawn floor "$WORK/sshd" 'sleep 300 & wait'; fl=$leader; wait_size "$fl" 2
    { row "$pair" "$$" "$(lstart_of "$pair")"; row "$fl" "$$" "$(lstart_of "$fl")"; } > "$WORK/stub.table"
    printf '%s\n%s\n' "$pair" "$fl" > "$WORK/stub.own"
    out=$(live_census --min-age 10 --reap --run-dir "$WORK/run-floor"); rc=$?
    if [ "$rc" -eq 2 ] && grepq "$out" -E "FLOOR $fl .*sshd" && untouched "$fl" 2 && untouched "$pair" 2; then pass "an sshd in the selection exits 2 and spares every selected group"; else fail "comm floor: rc=$rc $out"; fi

    only "$pair"
    out=$(STUB_FLOOR_PID=$pair live_census --min-age 10 --reap --run-dir "$WORK/run-exe"); rc=$?
    if [ "$rc" -eq 2 ] && grepq "$out" -E "FLOOR $pair .*/usr/libexec/" && untouched "$pair" 2; then pass "an exe under /usr/libexec exits 2 and signals nothing"; else fail "exe floor: rc=$rc $out"; fi
    out=$(STUB_FLOOR_PID=$pair live_census --min-age 10 --run-dir "$WORK/run-listfloor"); rc=$?
    if [ "$rc" -eq 0 ] && grepq "$out" -E "FLOOR $pair .*/usr/libexec/" && untouched "$pair" 2; then pass "list mode prints the FLOOR line and exits 0"; else fail "list-mode floor: rc=$rc $out"; fi

    {
        declare -f row lstart_of
        # shellcheck disable=SC2016
        echo 'row "$$" 1 "$(lstart_of "$$")" > "$STUB_TABLE"; echo "$$" > "$STUB_OWN"'
        # shellcheck disable=SC2016
        echo 'bash "$CENSUS" --min-age 10 --reap --run-dir "$SELF_RUN" > "$SELF_OUT" 2>&1; echo "$?" > "$SELF_RC"; sleep 300'
    } > "$WORK/self-body.sh"
    export SNAP CENSUS SELF_RUN="$WORK/run-self" SELF_OUT="$WORK/self.out" SELF_RC="$WORK/self.rc"
    PATH="$WORK/bin2:$PATH" STUB_COMMS="$WORK/stub.comms" STUB_OWN="$WORK/stub.own" STUB_TABLE="$WORK/stub.table" \
        ORPHAN_CENSUS_CGROUP_ROOT="$WORK/cg" spawn self bash "$(cat "$WORK/self-body.sh")"
    if waitfile "$WORK/self.rc" && [ "$(cat "$WORK/self.rc")" = 2 ] && grep -q "FLOOR $leader .*ancestor" "$WORK/self.out"; then pass "the census's own ancestor in the selection exits 2"; else fail "ancestor floor: rc=$(cat "$WORK/self.rc" 2>/dev/null) $(cat "$WORK/self.out" 2>/dev/null)"; fi

    spawn stray bash '( sleep 300 & ); sleep 300 & wait'; stray=$leader; wait_size "$stray" 3
    only "$stray"
    out=$(live_census --min-age 10 --reap --run-dir "$WORK/run-stray")
    if grepq "$out" -E "WARN $stray .*not a descendant.*not signalling" && untouched "$stray" 3; then pass "a group member outside the leader's descendants blocks the group"; else fail "two-sided membership: $out"; fi

    only "$pair"
    members=$("$REAL_PS" -eo pid=,pgid= | awk -v g="$pair" '$2 == g { print $1 }' | sort -n)
    out=$(live_census --min-age 10 --reap --expect 2 --run-dir "$WORK/run-ok")
    i=0; while [ "$(group_size "$pair")" -gt 0 ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    if [ "$(group_size "$pair")" -eq 0 ] && [ "$(awk '{ print $1 }' "$WORK/run-ok/reap-selection.txt" 2>/dev/null | sort -n)" = "$members" ]; then pass "--expect 2 reaps exactly the run's own processes, as written to the selection file"; else fail "exact reap: $out"; fi
    if untouched "$decoy" 2 && alive "$bpid" && alive "$cpid"; then pass "decoy groups survive"; else fail "a bystander was touched"; fi

    sleep 300 & orph=$!
    printf '%s 999999 %s 40:00 %s /usr/bin/bash %s/scripts/ci/test-gone.sh\n' "$orph" "$orph" "$(lstart_of "$orph")" "$HIM_ROOT" > "$WORK/stub.table"
    echo "$orph" > "$WORK/stub.own"
    out=$(live_census --min-age 10 --reap --run-dir "$WORK/run-parent")
    if grepq "$out" -E "WARN $orph .*parent.*not signalling" && alive "$orph"; then pass "an ORPHAN with a live parent at reap time is spared"; else fail "orphan parent re-check: $out"; fi
    out=$(STUB_VANISH_PID=$orph live_census --min-age 10 --reap --max 0 --run-dir "$WORK/run-omax"); rc=$?
    if [ "$rc" -eq 2 ] && alive "$orph"; then pass "the cap covers ORPHAN rows"; else fail "orphan cap: rc=$rc $out"; fi
    out=$(STUB_VANISH_PID=$orph live_census --min-age 10 --reap --expect 1 --run-dir "$WORK/run-orph")
    i=0; while alive "$orph" && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    if ! alive "$orph" && grepq "$out" -F "signalled $orph"; then pass "--expect 1 reaps the ORPHAN"; else fail "orphan reap: $out"; fi
fi

echo
if [ "$failures" -eq 0 ]; then
    echo "test-orphan-census.sh: ALL PASS"
    exit 0
fi
echo "test-orphan-census.sh: $failures FAILED"
exit 1
