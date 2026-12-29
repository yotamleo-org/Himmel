#!/usr/bin/env bash
# evidence: the orphan census claims a leaked Claude session shell (a marker shell leading its own process group under systemd --user) as SESSION, and leaves five look-alikes alone: a live claude parent, a nested marker shell, a service bash with no marker, a young shell and a merge-on-green watcher
# not-shown: a live process table, the cgroup scope lines, and --reap signalling a real group (test-orphan-census.sh runs those on Linux with stubbed ps)
# mutate: scripts/ci/orphan-census.sh::if (cmd ~ snap && cmd ~ argv0 && p == pg && !ancestor_claude(pp) && (allown || (p in own))) {::+1
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
census=scripts/ci/orphan-census.sh
[ -f "$census" ] || fail "run this driver from the repository root"

w="$(mktemp -d "${HOME:?}/ev-12851.XXXXXX")" || fail "no scratch directory" # prim-ok: sandbox HOME
trap 'rm -rf "$w"' EXIT

root="$(pwd -P)"
snap=/opt/u/.claude/shell-snapshots
cat > "$w/table" <<EOF
1|0|1|systemd|360000|20260101000000|/sbin/init
400|1|400|systemd|360000|20260101000100|/usr/lib/systemd/systemd --user
501|400|501|bash|2400|20261201000000|/usr/bin/bash -c -l source $snap/snapshot-bash-1700-abcd.sh && eval 'sleep 99'
510|501|501|bash|2400|20261201000200|/usr/bin/bash -c -l source $snap/snapshot-bash-1700-abcd.sh && eval 'sleep 97'
520|400|520|bash|2400|20261201000300|/usr/bin/bash /opt/u/.config/work/run.sh
530|400|530|bash|120|20261201000400|/usr/bin/bash -c -l source $snap/snapshot-bash-1700-young.sh && eval 'sleep 96'
540|999|540|bash|2400|20261201000500|/usr/bin/bash $root/scripts/merge-on-green.sh --pr 1
600|601|600|bash|2400|20261201000700|/usr/bin/bash -c -l source $snap/snapshot-bash-1700-live.sh && eval 'sleep 95'
601|1|601|claude|360000|20261201000800|/opt/u/.local/bin/claude
660|400|660|zsh|2400|20261201000900|/usr/bin/zsh -c source $snap/snapshot-zsh-abcdefghij.sh && eval 'sleep 94'
EOF

echo "census over a table with two leaked session shells (501, and 660 with the current snapshot name) and five look-alikes (510 nested, 520 no marker, 530 young, 540 watcher, 600 under a live claude)"
out="$(ORPHAN_CENSUS_INPUT="$w/table" bash "$census" --min-age 10 2>&1)" || fail "the census exited non-zero: $out"
printf '%s\n' "$out" | grep -E '^ +[0-9]+ |SUMMARY'

printf '%s\n' "$out" | grep -Eq '^ +501 +400 +2400s +SESSION' || fail "the leaked marker shell 501 (parent systemd --user, leads its own group) is not listed as SESSION"
printf '%s\n' "$out" | grep -Eq '^ +660 +400 +2400s +SESSION' || fail "the leaked shell 660 with a current snapshot name (no digit prefix) is not listed as SESSION"
for p in 510 520 530 540 600; do
    if printf '%s\n' "$out" | grep -Eq "^ +$p .* SESSION "; then
        fail "look-alike $p was claimed as SESSION"
    fi
done
echo "EVIDENCE-CLAIM holds"
exit 0
