#!/usr/bin/env bash
# selector: tree-scan
# Every script that execs `claude` applies a profile-derived
# --settings or carries a `launch-profile-ok: <reason>` marker.
# Platform: POSIX bash 3.2+, node.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SCAN="$HERE/launch-site-scan.mjs"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/launch-site-scan.XXXXXX")"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts"
printf '#!/usr/bin/env bash\nclaude --model x "hi"\n' > "$T/scripts/a.sh"
# shellcheck disable=SC2016  # $S is fixture text, not expanded here
printf '#!/usr/bin/env bash\nclaude --settings "$S" --model x "hi"\n' > "$T/scripts/b.sh"
printf '#!/usr/bin/env bash\n# launch-profile-ok: probe\nclaude -p "hi"\n' > "$T/scripts/c.sh"
printf '#!/usr/bin/env bash\n# launch-profile-ok-file: probes\nclaude -p "a"\nclaude -p "b"\n' > "$T/scripts/d.sh"
printf '#!/usr/bin/env bash\necho "claude --model x hi"\n' > "$T/scripts/e.sh"
out="$(node "$SCAN" "$T")"
case "$out" in *e.sh:2*) ok "T1 flags an unprofiled command emitted by echo" ;; *) bad "T1 did not flag e.sh: $out" ;; esac
case "$out" in *a.sh:2*) ok "T1 flags unprofiled site" ;; *) bad "T1 did not flag a.sh: $out" ;; esac
case "$out" in *b.sh*|*c.sh*|*d.sh*) bad "T1 flagged a covered site: $out" ;; *) ok "T1 covered sites pass" ;; esac

mkdir -p "$T/scripts/vm/install-check" "$T/scripts/other/install-check"
for f in vm/install-check/lib.sh vm/elsewhere.sh other/install-check/lib.sh; do
    printf '#!/usr/bin/env bash\nclaude -p "hi"\n' > "$T/scripts/$f"
done
out="$(node "$SCAN" "$T")"
case "$out" in *scripts/vm/install-check/*) bad "T3 asked the install check for a profile: $out" ;; *) ok "T3 a start in scripts/vm/install-check/ is not asked for a profile" ;; esac
case "$out" in *vm/elsewhere.sh:2*) ok "T3 the same line beside that folder is refused" ;; *) bad "T3 did not flag vm/elsewhere.sh: $out" ;; esac
case "$out" in *other/install-check/lib.sh:2*) ok "T3 the same line in another folder of that name is refused" ;; *) bad "T3 did not flag other/install-check: $out" ;; esac

mkdir -p "$T/home/.claude"; printf '{}\n' > "$T/home/.claude/settings.json"
for f in session upgrade; do
    said="$(env -i PATH="$PATH" HOME="$T/home" bash "$REPO/scripts/vm/install-check/$f.sh" HEAD 2>&1)"; rc=$?
    case "$rc $said" in "125 "*"not a throwaway test machine"*) ok "T4 $f.sh refuses a machine that does not say it is a test machine" ;; *) bad "T4 $f.sh without the sign: rc=$rc $said" ;; esac
    said="$(env -i PATH="$PATH" HOME="$T/home" CI=true bash "$REPO/scripts/vm/install-check/$f.sh" HEAD 2>&1)"; rc=$?
    case "$rc $said" in "125 "*"not a throwaway machine, nothing was done"*) ok "T4 $f.sh refuses a machine with a user's own settings" ;; *) bad "T4 $f.sh over a user's settings: rc=$rc $said" ;; esac
    said="$(env -i PATH="$PATH" HOME="$T/home" CI=true OPENROUTER_TEST_API_KEY=made-up bash "$REPO/scripts/vm/install-check/$f.sh" HEAD real 2>&1)"; rc=$?
    case "$rc $said" in "2 "*"HIMMEL_BILLED_OK=1"*) ok "T5 $f.sh does not call a real model on a key alone" ;; *) bad "T5 $f.sh real without the opt-in: rc=$rc $said" ;; esac
    said="$(env -i PATH="$PATH" HOME="$T/home" CI=true OPENROUTER_TEST_API_KEY=made-up HIMMEL_BILLED_OK=1 bash "$REPO/scripts/vm/install-check/$f.sh" HEAD real 2>&1)"; rc=$?
    case "$rc $said" in "125 "*"not a throwaway machine, nothing was done"*) ok "T5 $f.sh takes the real-model mode once it is asked for" ;; *) bad "T5 $f.sh real with the opt-in: rc=$rc $said" ;; esac
done

out="$(node "$SCAN" "$REPO")" || { bad "T2 scanner failed on the real tree"; out=""; }
if [ -z "$out" ] && [ "$FAIL" -eq 0 ]; then ok "T2 every launch site applies a profile or is allowlisted"; else bad "T2 unprofiled launch sites:"; echo "$out"; fi

echo "RESULT: pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
