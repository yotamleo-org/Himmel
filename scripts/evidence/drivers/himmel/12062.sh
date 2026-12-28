#!/usr/bin/env bash
# evidence: a change to the configuration page alone no longer chooses the suite that starts the merge gate; a suite that names the page stays chosen and the gate still points the reader at the page.
# verify: fix
# mutate: scripts/lib/review-merge-gate.sh::(the configuration page in docs)
# not-shown: plain data-file paths, unlabelled messages and other scripts still widen the list, and there is no count on the full Himmel tree
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

lister="$PWD/scripts/cr/impacted-suites.sh"
gate=scripts/lib/review-merge-gate.sh
work=$(mktemp -d "${TMPDIR:?}/ev-12062.XXXXXX") || { echo "EVIDENCE-CLAIM fails: mktemp"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
r="$work/repo"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t@t -C "$r" "$@"; }
put() { mkdir -p "$r/$(dirname "$1")" && printf '%s\n' "$2" > "$r/$1"; }

seed() {
    mkdir -p "$r/scripts/lib" && g init -q || return 1
    cp "$gate" "$r/$gate" || return 1
    put docs/configuration.md row || return 1
    put scripts/test-gate.sh 'bash "$d/lib/review-merge-gate.sh"' || return 1
    put scripts/test-page.sh 'grep -q x docs/configuration.md' || return 1
    g add -A && g commit -q -m seed || return 1
    put docs/configuration.md changed || return 1
    g add -A && g commit -q -m change
}
seed || { echo "EVIDENCE-CLAIM fails: cannot seed the fixture"; exit 1; }

list=$(cd "$r" && HIMMEL_IMPACTED_MEMO=0 bash "$lister" --shell 'HEAD~1..HEAD' 2>"$work/err") || { cat "$work/err"; echo "EVIDENCE-CLAIM fails: the lister failed"; exit 1; }
listed() { grep -qxF "scripts/$1.sh" <<< "$list"; }
bad=""
if listed test-page; then echo "   suite that names the page: listed"; else echo "   suite that names the page: not listed"; bad="$bad page-suite"; fi
if listed test-gate; then echo "   suite that starts the gate: listed"; bad="$bad gate-suite"; else echo "   suite that starts the gate: not listed"; fi
if grep -qF 'the configuration page in docs' "$r/$gate"; then echo "   gate message points at the page: yes"; else echo "   gate message points at the page: no"; bad="$bad message"; fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
