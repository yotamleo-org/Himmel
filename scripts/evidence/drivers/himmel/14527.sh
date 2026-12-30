#!/usr/bin/env bash
# evidence: importing a branch's NO-GOs starts as many programs beside twenty other-branch records as beside two, and damaged records are refused as before
# not-shown: the time on a real verdict store, and programs outside the list the driver counts; the shell itself still reads every record once
# verify: fix
# mutate: scripts/lib/go-gate.sh::files=$(_go_branch_candidates "$files" "$3") || exit 2
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14527.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME/.config/himmel" || fail "no fixture home"
# shellcheck source=scripts/lib/go-gate.sh
. "$tree/scripts/lib/go-gate.sh" || fail "cannot load the gate library"
printf '%064d\n' 1 > "$(go_key_file)" || fail "no fixture key"
head="$(printf '%040d' 1)"

signed() {
    local text mac
    text="$(printf '## Verdict\n\n%s\n\n%s\n\nEvidence.' "$4" "$5")"
    mac="$(printf '%s\n' "$text" | go_verdict_mac scope "$2" "$3")" || return 1
    [ -n "$mac" ] || return 1
    mkdir -p "$1/$2" || return 1
    printf '%s\nmac: %s\n' "$text" "$mac" > "$1/$2/$3.md"
}
nogo="**NO-GO** for head \`$head\`."
store() {
    local i others=$2
    signed "$1" mine judge "$nogo" "branch: feat/mine" || return 1
    for ((i = 0; i < others; i++)); do
        signed "$1" "q$i" judge "$nogo" "branch: feat/other" || return 1
    done
}
mkdir "$w/shim" || fail "no shim directory"
for tool in awk cat cut grep head mkdir mktemp mv node openssl rm sed sha256sum shasum sort tail tr wc xargs; do
    real="$(type -P "$tool")" || continue
    printf '#!/usr/bin/env bash\necho %q >> %q\nexec %q "$@"\n' "$tool" "$w/started" "$real" > "$w/shim/$tool" || fail "no shim"
    chmod +x "$w/shim/$tool" || fail "no shim"
done
started() (
    : > "$w/started"
    PATH="$w/shim:$PATH"
    hash -r
    go_import_branch_nogos "$1" 7 feat/mine scope >/dev/null || exit 1
    PATH="${PATH#"$w/shim:"}"
    hash -r
    wc -l < "$w/started" | tr -d ' '
)
answer() {
    local rc=0 got=no
    go_import_branch_nogos "$1" 7 feat/mine scope ${2:+"" "$2"} >/dev/null 2>&1 || rc=$?
    [ ! -e "$1/mine/import-pr7-judge.md" ] || got=yes
    echo "$rc $got"
}
expect() {
    local have
    have="$(answer "$2" "${4:-}")"
    echo "   $1: code and import: $have"
    [ "$have" = "$3" ] || fail "$1 answered '$have', not '$3'"
}

echo "== planted records"
store "$w/sig" 0 || fail fixture
sed 's/^Evidence\.$/changed/' "$w/sig/mine/judge.md" > "$w/changed" || fail fixture
cp "$w/changed" "$w/sig/mine/judge.md" || fail fixture
expect "a changed record of the branch" "$w/sig" "2 no"
store "$w/unruled" 0 || fail fixture
signed "$w/unruled" mine judge "No ruling yet." "branch: feat/mine" || fail fixture
expect "a record of the branch with no ruling" "$w/unruled" "2 no"
store "$w/body" 0 || fail fixture
signed "$w/body" mine judge "$nogo" $'model: m\n\nbranch: feat/mine' || fail fixture
expect "a branch line in the text only" "$w/body" "0 no"
store "$w/pr" 0 || fail fixture
signed "$w/pr" mine judge "$nogo" $'pr: 3\nbranch: feat/mine' || fail fixture
expect "a record already tied to a pull request" "$w/pr" "0 no"
for kind in empty nul absent; do
    store "$w/$kind" 1 || fail fixture
    case "$kind" in
        empty) : > "$w/$kind/q0/judge.md" ;;
        nul) printf 'branch: feat/other\0\n' >> "$w/$kind/q0/judge.md" ;;
        absent) rm -f "$w/$kind/q0/judge.md" ;;
    esac
    expect "another branch's record that is $kind" "$w/$kind" "2 no" "$w/$kind/q0/judge.md
$w/$kind/mine/judge.md"
done

echo "== programs started"
store "$w/two" 2 || fail fixture
store "$w/twenty" 20 || fail fixture
two=$(started "$w/two") || fail "the import beside two records failed"
twenty=$(started "$w/twenty") || fail "the import beside twenty records failed"
[ "$two" -gt 0 ] || fail "no program start was counted"
echo "   beside two other records: $two, beside twenty: $twenty"
[ -e "$w/twenty/mine/import-pr7-judge.md" ] || fail "the branch's NO-GO was not imported"
[ "$two" -eq "$twenty" ] || fail "the count grows with the other records"
echo "EVIDENCE-CLAIM holds"
