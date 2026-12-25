#!/usr/bin/env bash
# check26.sh - the judge phase of ready-check check 26 "Live verification": judges each title key's driver through the anchor's verify.py and appends a row to <git-dir>/verify/check26.jsonl.
#   check26.sh --pr <N> --head <40 hex> --base <40 hex> --title <title> --keys "<KEY>..." --names <name-status file> [--scratch-unavailable] [--anchor <dir>] [--git-dir <dir>] [--deadline-at <epoch>] [--cross-repo 0|1] [--dep-pr 0|1] [--proof-dir <mirror dir>]
set -u

pr="" head="" base="" title="" keys="" names="" anchor="" gitdir="" deadline_at="" cross=0 dep=0 print_mode=0 usage_err="" scratch_na=0 proof_dir=""
while [ $# -gt 0 ]; do
    case "$1" in
        --pr) pr="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --head) head="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --base) base="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --title) title="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --keys) keys="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --names) names="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --proof-dir) proof_dir="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --anchor) anchor="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --git-dir) gitdir="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --deadline-at) deadline_at="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --cross-repo)
            case "${2:-}" in
                0|1) cross="$2"; shift 2 ;;
                *) [ -n "$usage_err" ] || usage_err="--cross-repo needs 0 or 1"; shift ;;
            esac ;;
        --dep-pr) dep="${2:-0}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --scratch-unavailable) scratch_na=1; shift ;;
        --print-mode) print_mode=1; shift ;;
        *) [ -n "$usage_err" ] || usage_err="unknown argument $1"; shift ;;
    esac
done
[ -n "$anchor" ] || anchor="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

NL=$'\n'
start=$(date +%s)
mode=enforce
gm="$anchor/scripts/verify/gate-mode"
if cmp -s "$gm" <(printf 'observe') 2>/dev/null || cmp -s "$gm" <(printf 'observe\n') 2>/dev/null; then mode=observe; fi  # swallow-ok: a missing file or cmp leaves enforce

record="$anchor/scripts/evidence/record.sh"
required="$anchor/scripts/evidence/required.sh"
scratch=""
pgids=""
cleanup() {
    local g
    for g in $pgids; do kill -TERM -- "-$g" 2>/dev/null; done  # swallow-ok: the group may already be gone
    [ -z "$scratch" ] || rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'cleanup; exit 143' TERM INT HUP

unmatched="" pkg_dirs="" klass="" reason="" verdict=""
json_list() { printf '%s\n' "$1" | awk 'NF' | jq -R . | jq -cs .; }
write_row() {
    local wall_ms row lg
    case "$pr" in ''|*[!0-9]*) return 0 ;; esac
    [ -n "$gitdir" ] || return 0
    wall_ms=$(( ($(date +%s) - start) * 1000 ))
    mkdir -p "$gitdir/verify" 2>/dev/null || return 0  # swallow-ok: an unwritable ledger never changes the verdict
    row=$(jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson pr "$pr" --arg head "$head" --arg mode "$mode" \
        --arg verdict "$verdict" --arg class "$klass" --arg reason "$reason" --argjson wall "$wall_ms" \
        --argjson unmatched "$(json_list "$unmatched")" --argjson pkg "$(json_list "$pkg_dirs")" \
        '{ts:$ts,pr:$pr,head:$head,mode:$mode,verdict:$verdict,class:$class,reason:$reason,wall_ms:$wall,unmatched:$unmatched,pkg_dirs:$pkg}' 2>/dev/null) || return 0  # swallow-ok: an unbuildable row never changes the verdict
    lg="${ledger:-$gitdir/verify/check26.jsonl}"
    command -v flock >/dev/null 2>&1 || return 0
    ( flock -w 30 9 && printf '%s\n' "$row" >&9 ) 9>>"$lg" 2>/dev/null  # swallow-ok: an unwritable ledger never changes the verdict  # prim-ok: the helper sources no prim.sh and the lock covers one append
}

finish() {
    local kind="$1" msg="$3"
    klass="$2"; reason="$msg"
    case "$kind" in
        pass) verdict=pass; echo "[PASS] 26. $msg"; write_row; exit 0 ;;
        not-required) verdict=not-required; echo "[PASS] 26. $msg"; write_row; exit 0 ;;
        fail)
            if [ "$mode" = observe ]; then verdict=would-fail; echo "[WARN] 26. $msg (observe: would fail)"; write_row; exit 0; fi
            verdict=fail; echo "[FAIL] 26. $msg"; write_row; exit 1 ;;
        unread)
            verdict=unread
            if [ "$mode" = observe ]; then echo "[WARN] 26. unread $msg (observe: would fail)"; write_row; exit 0; fi
            echo "[FAIL] 26. unread $msg"; write_row; exit 1 ;;
    esac
}

if [ "$print_mode" -eq 1 ]; then
    [ -z "$usage_err" ] || { echo "[FAIL] 26. unread usage ($usage_err)" >&2; exit 2; }
    echo "$mode"; exit 0
fi
[ -n "$gitdir" ] || gitdir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || gitdir=""
case "$deadline_at" in *[!0-9]*) usage_err="--deadline-at needs digits" ;; esac
[ -z "$usage_err" ] || finish unread "" "usage ($usage_err)"
case "$pr" in ''|*[!0-9]*) finish unread "" "usage (--pr needs digits)" ;; esac
[[ $head =~ ^[0-9a-f]{40}$ ]] || finish unread "" "usage (--head needs 40 hex)"
[ "$scratch_na" -eq 0 ] || finish unread "" "scratch-unavailable"
[ -n "$names" ] && [ -f "$names" ] && [ -r "$names" ] || finish unread "" "usage (--names needs a file)"
[ -n "$gitdir" ] || gitdir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || gitdir=""
[ -n "$gitdir" ] || finish unread "" "usage (cannot resolve the git directory)"
ledger="$gitdir/verify/check26.jsonl"
[ "$cross" != 1 ] || finish unread "" "fork-pr"
[[ $base =~ ^[0-9a-f]{40}$ ]] || finish unread "" "merge-base"
{ [ -f "$record" ] && [ -f "$required" ]; } || finish unread "" "toolchain-missing"

present="" deleted="" added="" modified="" allpaths="" driverchg="" ns_bad="" st=""
while IFS= read -r -d '' st; do
    b=""
    case "$st" in
        R*|C*)
            IFS= read -r -d '' a || { ns_bad="truncated"; break; }
            IFS= read -r -d '' b || { ns_bad="truncated"; break; } ;;
        *) IFS= read -r -d '' a || { ns_bad="truncated"; break; } ;;
    esac
    case "$a$b" in *"$NL"*) ns_bad="newline-in-path"; break ;; esac
    case "$st" in
        A) present="$present$a$NL"; added="$added$a$NL"; allpaths="$allpaths$a$NL"; driverchg="$driverchg$a$NL" ;;
        M|T) present="$present$a$NL"; modified="$modified$a$NL"; allpaths="$allpaths$a$NL"; driverchg="$driverchg$a$NL" ;;
        D) deleted="$deleted$a$NL"; allpaths="$allpaths$a$NL" ;;
        R*|C*) present="$present$b$NL"; added="$added$b$NL"; allpaths="$allpaths$b$NL"; driverchg="$driverchg$b$NL"
            case "$st" in R100) ;; R*) modified="$modified$a$NL" ;; esac
            case "$st" in R*) deleted="$deleted$a$NL"; allpaths="$allpaths$a$NL" ;; esac ;;
    esac
done < "$names"
[ -n "$ns_bad" ] || [ -z "$st" ] || ns_bad="truncated"
[ -z "$ns_bad" ] || finish unread "" "names-$ns_bad"
runtime_of() {
    local p sorted; local -a args=()
    sorted=$(printf '%s' "$1" | sort -u) || return 3
    while IFS= read -r p; do [ -z "$p" ] || args+=("$p"); done <<EOF
$sorted
EOF
    [ "${#args[@]}" -gt 0 ] || return 0
    bash "$required" runtime "${args[@]}"
}
runtime_all=$(runtime_of "$allpaths") || finish unread "" "required-runtime"
runtime_present=$(runtime_of "$present") || finish unread "" "required-runtime"

tsv="$anchor/scripts/verify/paths.tsv"
class_match() {
    local want="$1" path="$2" c ere
    [ -f "$tsv" ] || return 1
    while IFS=$'\t' read -r c ere; do
        [ "$c" = "$want" ] || continue
        grep -qE -- "$ere" <<<"$path" && return 0
    done < "$tsv"
    return 1
}
nearest_pkg() {
    local d
    d="$(dirname "$1")"
    while [ "$d" != . ] && [ "$d" != / ]; do
        git cat-file -e "$head:$d/package.json" 2>/dev/null && { printf '%s' "$d"; return 0; }
        d="$(dirname "$d")"
    done
    return 1
}
if [ -n "$runtime_all" ]; then
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        matched=0
        for c in ui t2 t3 vm-only darwin; do class_match "$c" "$p" && matched=1; done
        [ "$matched" -eq 1 ] || unmatched="$unmatched$p$NL"
        d=$(nearest_pkg "$p") || continue
        case "$d" in scripts/config-ui/tests/e2e*|scripts/config-ui/agui-web*) continue ;; esac
        pkg_dirs="$pkg_dirs$d$NL"
    done <<EOF
$runtime_present
EOF
    pkg_dirs=$(printf '%s' "$pkg_dirs" | sort -u) || finish unread "" "required-runtime"
fi

[ -n "$runtime_all" ] || finish not-required "" "not required (no runtime file)"
[ "$dep" != 1 ] || finish not-required "" "not required (dependency-only PR)"
n_commits=$(git rev-list --no-merges "$base..$head" 2>/dev/null | wc -l | tr -d ' ')
if [ "$n_commits" = 1 ]; then
    rv=$(git log -1 --format=%B "$head" 2>/dev/null | sed -n 's/^This reverts commit \([0-9a-f]\{40\}\).*/\1/p' | head -n 1)
    if [ -n "$rv" ] && git merge-base --is-ancestor "$rv" refs/remotes/origin/main 2>/dev/null; then
        rv_dir=$(mktemp -d "${TMPDIR:?}/check26-rv.XXXXXX" 2>/dev/null) || rv_dir=""  # prim-ok: the helper sources no prim.sh  # swallow-ok: no scratch skips the exemption and the PR is judged on its merits
        rv_tree=""
        if [ -n "$rv_dir" ]; then
            rv_tree=$(GIT_INDEX_FILE="$rv_dir/idx" git read-tree "$base" 2>/dev/null && git diff --binary --no-textconv --src-prefix=a/ --dst-prefix=b/ "$rv^" "$rv" 2>/dev/null | GIT_INDEX_FILE="$rv_dir/idx" git apply -R --cached 2>/dev/null && GIT_INDEX_FILE="$rv_dir/idx" git write-tree 2>/dev/null) || rv_tree=""  # swallow-ok: a failed reverse apply means no exemption
            rm -rf -- "$rv_dir"
        fi
        [ -z "$rv_tree" ] || [ "$rv_tree" != "$(git rev-parse "$head^{tree}" 2>/dev/null)" ] || finish not-required "revert" "not required (revert of a main commit)"
    fi
fi
[ "$runtime_all" != "scripts/verify/gate-mode" ] || finish not-required "" "gate mode change (trust review owns it)"
[ "$(uname -s)" = Linux ] || finish unread "" "platform"
command -v flock >/dev/null 2>&1 || finish unread "" "no-flock"

scratch=$(mktemp -d "${TMPDIR:?}/check26.XXXXXX" 2>/dev/null) || finish unread "" "scratch-unavailable"  # prim-ok: the helper sources no prim.sh  # swallow-ok: no scratch reads as unread scratch-unavailable
printf '%s\n' "$title" > "$scratch/title"
verify="$anchor/scripts/evidence/verify.py"
[ -f "$verify" ] || finish unread "" "toolchain-missing"
[ -n "$keys" ] || finish fail "" "no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key"

va=(--head "$head" --base "$base" --keys "$keys" --names "$names" --profile ready --anchor "$anchor" --report "$scratch/report.json")
[ -z "$title" ] || va+=(--title-file "$scratch/title")
[ -z "$deadline_at" ] || va+=(--deadline-at "$deadline_at")
[ -z "$proof_dir" ] || va+=(--proof-dir "$proof_dir")
git -C "$anchor" cat-file -e "$head^{commit}" 2>/dev/null || timeout 10 git -C "$anchor" fetch -q origin "$head" 2>/dev/null  # swallow-ok: a head that stays missing ends as the verifier's own verdict  # gnu-ok: the helper refuses non-Linux platforms
set -m
python3 -I "$verify" "${va[@]}" > "$scratch/verify.out" 2> "$scratch/verify.err" < /dev/null &
vpid=$!
set +m
pgids="$vpid"
wait "$vpid"
pgids=""

pass_lines="" fail_msg="" unread_msg="" nr_line="" seen=0
note_fail() { fail_msg="${fail_msg:+$fail_msg; }$1"; }
note_unread() { unread_msg="${unread_msg:+$unread_msg; }$1"; }
while IFS=' ' read -r tag key verdict _ reason; do
    [ "$tag" = evidence ] || continue
    seen=1
    case "$verdict" in
        pass) pass_lines="$pass_lines${reason%% *} $key ${reason#* }$NL" ;;
        not-required) nr_line="${nr_line:-$reason}" ;;
        fail)
            case "$reason" in
                missing-evidence) note_fail "no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key" ;;
                *) note_fail "$key: $reason" ;;
            esac ;;
        unread) note_unread "$reason" ;;
        *) note_unread "$verdict $reason" ;;
    esac
done < "$scratch/verify.out"
[ "$seen" -eq 1 ] || finish unread "" "verify-failed"
classes=$(jq -r '[.[] | .cls // empty] | unique | join("+")' "$scratch/report.json" 2>/dev/null) || classes=""  # swallow-ok: the class column is a ledger label only

[ -z "$fail_msg" ] || finish fail "$classes" "$fail_msg"
[ -z "$unread_msg" ] || finish unread "$classes" "$unread_msg"
if [ -z "$pass_lines" ] && [ -n "$nr_line" ]; then finish not-required "$classes" "${nr_line#evidence: }"; fi
summary=$(printf '%s' "$pass_lines" | awk 'NF' | paste -sd';' - | sed 's/;/; /g')
finish pass "$classes" "verified: $summary $(( $(date +%s) - start )) s"
