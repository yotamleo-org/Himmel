#!/usr/bin/env bash
# evidence: a git push running the configured pre-push range gates refuses a test with no Promise: line and an unannotated host-file read sink, and passes the fixed branch.
# not-shown: the pre-commit framework's own dispatch and the other pre-push hooks; the driver runs these two entries from a plain git hook
set -u

repo="${EVIDENCE_REPO:-$PWD}"
cfg="$repo/.pre-commit-config.yaml"
[ -r "$cfg" ] || { echo "setup: no .pre-commit-config.yaml under the repo"; exit 2; }
work="$(mktemp -d "${TMPDIR:-$HOME}/ev-12773.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

entries="$(awk '
    function flush() { if (entry ~ /scripts\/ci\/check-(test-ratchet|host-file-read-sinks)\.sh/ && push) print entry; entry = ""; push = 0 }
    $1 == "-" && $2 == "id:" || NF == 0 { flush() }
    $1 == "entry:" { entry = $0; sub(/^[ \t]*entry:[ \t]*/, "", entry) }
    $1 == "stages:" && /pre-push/ { push = 1 }
    END { flush() }' "$cfg")" || { echo "setup: cannot read the pre-push entries"; exit 2; }
echo "pre-push range gates configured:"
printf '%s\n' "${entries:-(none)}"

fx="$work/repo"
g() { git -C "$fx" -c user.email=ev -c user.name=Fixture -c commit.gpgsign=false "$@"; }
git init -q --bare "$work/remote.git" && git init -q "$fx" && mkdir -p "$fx/scripts/ci" || exit 2
cp "$repo/scripts/ci/check-test-ratchet.sh" "$repo/scripts/ci/check-host-file-read-sinks.sh" "$fx/scripts/ci/" || exit 2
g add -A && g commit -qm base && g remote add origin "$work/remote.git" && g push -q origin HEAD:refs/heads/main || exit 2
g fetch -q origin || exit 2
printf '#!/bin/sh\nrc=0\n' > "$fx/.git/hooks/pre-push" || exit 2
while IFS= read -r e; do
    [ -z "$e" ] || printf '%s || rc=1\n' "$e" >> "$fx/.git/hooks/pre-push" || exit 2
done <<< "$entries"
printf 'exit %s\n' "\$rc" >> "$fx/.git/hooks/pre-push" && chmod +x "$fx/.git/hooks/pre-push" || exit 2

bad=0
push_branch() {
    local label="$1" want="$2" out rc=0 got=passed
    out="$(g push origin HEAD:refs/heads/topic 2>&1)" || rc=$?
    [ "$rc" -eq 0 ] || got=refused
    echo "$label: push $got"
    printf '%s\n' "$out" | grep -E '^FAIL|launch\.sh:[0-9]'
    [ "$got" = "$want" ] || bad=$((bad + 1))
    [ "$rc" -ne 0 ] || g push -q origin :refs/heads/topic || exit 2
}

g checkout -q -b no-promise && printf 'echo new\n' > "$fx/test-new.sh" && g add -A && g commit -qm test || exit 2
push_branch "test with no Promise: line" refused
sink="prompt=\"\$(cat \"\$1\")\""
g checkout -q -b sink origin/main && printf '%s\n' "$sink" > "$fx/launch.sh" && g add -A && g commit -qm sink || exit 2
push_branch "unannotated host-file read sink" refused
g checkout -q -b clean origin/main &&
    printf '# Promise: a planted case stays green.\n' > "$fx/test-new.sh" &&
    printf '%s # read-sink-ok: fixture\n' "$sink" > "$fx/launch.sh" && g add -A && g commit -qm clean || exit 2
push_branch "promise and read-sink-ok present" passed

if [ "$bad" -eq 0 ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $bad of 3 pushes ended the wrong way"
exit 1
