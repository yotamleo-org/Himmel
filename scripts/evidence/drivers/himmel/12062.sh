#!/usr/bin/env bash
# evidence: a message sentence that names a .md, .json or .tsv file no longer pulls the helper's suite into the impacted list; a plain path, a command that is run, a suite naming the file and a real sourced helper stay listed.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::return !runs(nm)
# not-shown: a script that is executed and never sourced still widens the list (bash manual on source: https://www.gnu.org/software/bash/manual/bash.html#Bourne-Shell-Builtins), and no count on the full Himmel tree
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

lister="$PWD/scripts/cr/impacted-suites.sh"
work=$(mktemp -d "${TMPDIR:?}/ev-12062.XXXXXX") || { echo "EVIDENCE-CLAIM fails: mktemp"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
r="$work/repo"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t@t -C "$r" "$@"; }
put() { mkdir -p "$r/$(dirname "$1")" && printf '%s\n' "$2" > "$r/$1"; }

seed() {
    local e k p
    mkdir -p "$r" && g init -q || return 1
    for e in md json tsv; do
        put "data/page-row.$e" row || return 1
        p="data/page-row.$e"
        put "scripts/lib/msg-$e.sh" 'hold="${hold}HOLD: a reviewer must pass first ('"$p"')."$'\''\n'\'$'\n''. "$other"' || return 1
        put "scripts/lib/path-$e.sh" 'f="$d/'"$p"$'"\n. "$other"' || return 1
        put "scripts/lib/eval-$e.sh" 'c="check the ready state in '"$p"$'"\neval "$c"\n. "$other"' || return 1
        for k in msg path eval; do put "scripts/test-$k-$e.sh" "bash \"\$d/lib/$k-$e.sh\"" || return 1; done
        put "scripts/test-names-$e.sh" "grep -q x $p" || return 1
    done
    put scripts/lib/real-row.sh '# helper' || return 1
    put scripts/lib/own-row.sh $'lib="$d/lib/real-row.sh"\n. "$lib"' || return 1
    put scripts/test-own-row.sh 'bash "$d/lib/own-row.sh"' || return 1
    g add -A && g commit -q -m seed || return 1
    for e in md json tsv; do put "data/page-row.$e" changed || return 1; done
    put scripts/lib/real-row.sh '# changed' || return 1
    g add -A && g commit -q -m change
}
seed || { echo "EVIDENCE-CLAIM fails: cannot seed the fixture"; exit 1; }

list=$(cd "$r" && HIMMEL_IMPACTED_MEMO=0 bash "$lister" --shell 'HEAD~1..HEAD' 2>"$work/err") || { echo "EVIDENCE-CLAIM fails: the lister failed"; exit 1; }
listed() { grep -qxF "scripts/$1.sh" <<< "$list"; }
bad=""
for e in md json tsv; do
    if listed "test-msg-$e"; then echo "   $e message only: listed"; bad="$bad $e-message"; else echo "   $e message only: not listed"; fi
    for k in path eval; do
        if listed "test-$k-$e"; then echo "   $e $k: listed"; else echo "   $e $k: not listed"; bad="$bad $e-$k"; fi
    done
    if listed "test-names-$e"; then echo "   $e named by a suite: listed"; else echo "   $e named by a suite: not listed"; bad="$bad $e-named"; fi
done
if listed test-own-row; then echo "   sourced helper: listed"; else echo "   sourced helper: not listed"; bad="$bad sourced-helper"; fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
