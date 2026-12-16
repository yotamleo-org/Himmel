#!/usr/bin/env bash
# check26.sh - the judge phase of ready-check check 26 "Live verification": re-runs each changed driver through the anchor's record.sh --mode verify and appends a row to <git-dir>/verify/check26.jsonl.
#   check26.sh --pr <N> --head <40 hex> --base <40 hex> --title <title> --keys "<KEY>..." --names <name-status file> [--scratch-unavailable] [--anchor <dir>] [--git-dir <dir>] [--deadline-at <epoch>] [--cross-repo 0|1] [--dep-pr 0|1]
set -u

pr="" head="" base="" title="" keys="" names="" anchor="" gitdir="" deadline_at="" cross=0 dep=0 print_mode=0 usage_err="" scratch_na=0
while [ $# -gt 0 ]; do
    case "$1" in
        --pr) pr="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --head) head="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --base) base="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --title) title="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --keys) keys="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
        --names) names="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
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

K=10 R=15 T=25
NL=$'\n'
start=$(date +%s)
mode=enforce
gm="$anchor/scripts/verify/gate-mode"
gm_text=""
if [ -r "$gm" ]; then
    if [ "$(tr -d '\000' < "$gm" | wc -c | tr -d ' ')" = "$(wc -c < "$gm" | tr -d ' ')" ]; then
        gm_text="$(cat "$gm" 2>/dev/null; printf x)"
    else
        gm_text="nul"
    fi
fi
case "$gm_text" in "observe${NL}x"|"observex") mode=observe ;; esac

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

[ "$print_mode" -eq 0 ] || { echo "$mode"; exit 0; }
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
runtime_deleted=$(runtime_of "$deleted") || finish unread "" "required-runtime"
runtime_added=$(runtime_of "$added") || finish unread "" "required-runtime"
runtime_modified=$(runtime_of "$modified") || finish unread "" "required-runtime"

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
ttype=$(printf '%s' "$title" | sed -E 's/^[[:space:]]+//')
case "$ttype" in
    Revert\ \"*) ttype=revert ;;
    *) ttype="${ttype%%[(!:]*}"; ttype=$(printf '%s' "$ttype" | tr '[:upper:]' '[:lower:]') ;;
esac
fits() {
    case "$1" in data|macos-only|vm-only|operator:*) return 0 ;; esac
    case "$ttype" in
        fix) [ "$1" = fix ] ;;
        feat) [ "$1" = feature ] || [ "$1" = fix ] ;;
        refactor|perf) [ "$1" = refactor ] ;;
        *) [ "$1" = fix ] || [ "$1" = refactor ] ;;
    esac
}
changed_driver() {
    grep -qxF -- "$1" <<<"$driverchg"
}
drivers=""
for key in $keys; do
    proj=$(printf '%s' "${key%%-*}" | tr '[:upper:]' '[:lower:]')
    dpath="scripts/evidence/drivers/$proj/${key#*-}.sh"
    changed_driver "$dpath" && drivers="$drivers$key $dpath$NL"
done
[ -n "$drivers" ] || finish fail "" "no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key"

all_deleted=0
[ -n "$runtime_present" ] || all_deleted=1
all_data=1
ui_path=0
while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in *.json|*.tsv|*.csv|*.toml|*.yml|*.yaml|*.conf) ;; *) all_data=0 ;; esac
    ! class_match ui "$p" || ui_path=1
done <<EOF
$runtime_all
EOF

EVIDENCE_TIMEOUT_S=60
run_side() {
    local dir="$1" key="$2" side="$3" expect="$4" ref="$5"; shift 5
    mkdir -p "$dir"
    set -m
    (
        rc=0
        EVIDENCE_TIMEOUT="$EVIDENCE_TIMEOUT_S" bash "$record" --mode verify --ticket "$key" --side "$side" --ref "$ref" \
            --driver-ref "$head" --expect "$expect" --out "$dir/out" "$@" > "$dir/stdout" 2> "$dir/stderr" < /dev/null || rc=$?
        echo "$rc" > "$dir/rc"
    ) &
    pgids="$pgids $!"
    set +m
}
side_state() {
    local rc word
    rc=$(cat "$1/rc" 2>/dev/null) || rc=""
    case "$rc" in
        0) echo ok ;;
        1) echo fail ;;
        2)
            word=$(sed -n 's/^EVIDENCE-REFUSED \([^ ]*\).*/\1/p' "$1/stderr" 2>/dev/null | head -n 1)
            case "$word" in
                timeout|output-cap|trace-unavailable|no-sandbox-available|tool-missing|scratch-unavailable|toolchain-not-main|mutate-invalid|flow-missing|header-invalid|no-claim) echo "unread:$word" ;;
                "") echo "unread:unknown-norefusal" ;;
                *) echo "unread:unknown-$word" ;;
            esac ;;
        *) echo "unread:unknown-rc${rc:-none}" ;;
    esac
}
in_opened() { grep -qxF -- "$1" "$2/opened.txt" 2>/dev/null; }
any_in_opened() {
    local list="$1" dir="$2" p
    while IFS= read -r p; do
        [ -z "$p" ] || ! in_opened "$p" "$dir" || return 0
    done <<EOF
$list
EOF
    return 1
}

lock_ledger() {
    local lk="${ledger:-$gitdir/verify/check26.jsonl}"
    command -v flock >/dev/null 2>&1 || return 1
    mkdir -p "$gitdir/verify" 2>/dev/null || return 0  # swallow-ok: an unwritable receipt store never changes the verdict
    ( flock -w 30 9 && "$@" ) 9>>"$lk" 2>/dev/null  # swallow-ok: an unwritable receipt store never changes the verdict  # prim-ok: the helper sources no prim.sh and the lock covers one receipt set
}
store_receipts() {
    local s e rd="$gitdir/verify/$head" src tmp
    mkdir -p "$rd" 2>/dev/null || return 0  # swallow-ok: receipts are a record, no check reads them
    for s in $sides; do
        for e in json:side.json txt:opened.txt; do
            src="$dwork/$s/out/${e#*:}"
            [ -f "$src" ] || continue
            tmp=$(mktemp "$rd/.receipt.XXXXXX" 2>/dev/null) || continue  # prim-ok: the helper sources no prim.sh  # swallow-ok: receipts are a record, no check reads them
            if cp "$src" "$tmp" 2>/dev/null && mv "$tmp" "$rd/$key-$s.${e%%:*}" 2>/dev/null; then  # swallow-ok: receipts are a record, no check reads them
                :
            else
                rm -f -- "$tmp"
            fi
        done
    done
}

pass_lines="" fail_msg="" unread_msg="" classes=""
note_fail() { fail_msg="${fail_msg:+$fail_msg; }$1"; }
note_unread() { unread_msg="${unread_msg:+$unread_msg; }$1"; }

while IFS=' ' read -r key dpath; do
    [ -n "$key" ] || continue
    dwork="$scratch/$key"
    mkdir -p "$dwork"
    if ! git show "$head:$dpath" > "$dwork/driver.sh" 2>/dev/null; then note_unread "driver-missing $dpath"; continue; fi
    hdr=$(bash "$record" --print-header "$dwork/driver.sh" 2> "$dwork/hdr.err" < /dev/null) || {
        w=$(sed -n 's/^EVIDENCE-REFUSED //p' "$dwork/hdr.err" | head -n 1)
        note_fail "$key: ${w:-header-invalid}"; continue; }
    cls=$(printf '%s\n' "$hdr" | awk -F'\t' '$1 == "verify" { print $2 }')
    mut=$(printf '%s\n' "$hdr" | awk -F'\t' '$1 == "mutate" { print $2 }')
    if [ -z "$cls" ]; then note_fail "$key: driver has no '# verify:' line in its header"; continue; fi
    case "$cls" in
        fix|feature|refactor|data) ;;
        macos-only|vm-only|operator:*) note_unread "waiver-not-judged $cls"; continue ;;
        *) note_fail "$key: header-invalid verify ($cls)"; continue ;;
    esac
    classes="${classes:+$classes+}$cls"
    if ! fits "$cls"; then note_fail "$key: class $cls does not fit title type $ttype"; continue; fi
    if [ "$ui_path" -eq 1 ]; then note_unread "ui-not-judged"; continue; fi
    if [ "$cls" = data ] && [ "$all_data" -ne 1 ]; then note_fail "$key: data needs data files only"; continue; fi
    need_mutant=0
    if [ "$cls" = refactor ]; then
        if [ "$all_deleted" -eq 1 ]; then
            [ -z "$mut" ] || { note_fail "$key: header-invalid mutate (a deletions-only PR has nothing to mutate)"; continue; }
        else
            [ -n "$mut" ] || { note_fail "$key: refactor needs a '# mutate: <path>:<line>' header line"; continue; }
            grep -qxF -- "${mut%:*}" <<<"$runtime_present" || { note_fail "$key: mutate-invalid (${mut%:*} is not a changed runtime file)"; continue; }
            need_mutant=1
        fi
    fi

    if [ -n "$deadline_at" ]; then
        ts=$(( 10#$deadline_at - $(date +%s) - K - R - T ))
        [ "$ts" -le 60 ] || ts=60
        if [ "$ts" -lt 20 ]; then note_unread "budget"; continue; fi
        EVIDENCE_TIMEOUT_S=$ts
    fi
    git -C "$anchor" cat-file -e "$head^{commit}" 2>/dev/null || timeout 10 git -C "$anchor" fetch -q origin "$head" 2>/dev/null  # swallow-ok: a missing object ends as unread from record.sh  # gnu-ok: the helper refuses non-Linux platforms

    pgids=""
    case "$cls" in
        data) sides="after1 after2" ;;
        refactor) sides="before after1 after2"; [ "$need_mutant" -eq 0 ] || sides="$sides mutant" ;;
        *) sides="before after1 after2" ;;
    esac
    for s in $sides; do
        case "$s" in
            before) exp=fails; [ "$cls" != refactor ] || exp=holds; run_side "$dwork/$s" "$key" before "$exp" "$base" ;;
            after1|after2) run_side "$dwork/$s" "$key" after holds "$head" ;;
            mutant) run_side "$dwork/$s" "$key" mutant fails "$head" --base "$base" --mutate "$mut" ;;
        esac
    done
    wait
    pgids=""

    d_fail="" d_unread=""
    for s in $sides; do
        st=$(side_state "$dwork/$s")
        case "$st" in
            ok) ;;
            fail) if [ "$s" = mutant ]; then d_fail="${d_fail:+$d_fail, }mutant did not fail"; else d_fail="${d_fail:+$d_fail, }$s claim mismatch"; fi ;;
            unread:*) d_unread="${d_unread:+$d_unread, }${st#unread:}" ;;
        esac
    done
    lock_ledger store_receipts
    if [ -n "$d_fail" ]; then note_fail "$key: $d_fail"; continue; fi
    if [ -n "$d_unread" ]; then note_unread "$d_unread"; continue; fi

    a1="$dwork/after1/out"; a2="$dwork/after2/out"; b="$dwork/before/out"
    why=""
    cmp -s "$a1/transcript.txt" "$a2/transcript.txt" || why="nondeterministic: the two After transcripts differ"
    [ -n "$why" ] || [ "$cls" != refactor ] || cmp -s "$b/transcript.txt" "$a1/transcript.txt" || why="nondeterministic: Before and After transcripts differ"
    if [ -z "$why" ]; then
        for tr in "$a1/transcript.txt" "$a2/transcript.txt" "$b/transcript.txt"; do
            [ -f "$tr" ] || continue
            for h in "$head" "$base" "${head:0:12}" "${base:0:12}"; do
                ! grep -qF -- "$h" "$tr" || why="observable names a commit"
            done
        done
    fi
    if [ -z "$why" ]; then
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            case "$p" in *.sh|*.py|*.mjs|*.js|*.ts|*.tsx|*.jsx) ;; *) continue ;; esac
            ! class_match darwin "$p" || continue
            in_opened "$p" "$a1" || in_opened "$p" "$a2" || why="added file $p was never opened by the After run"
        done <<EOF
$runtime_added
EOF
    fi
    if [ -z "$why" ] && [ "$cls" != data ]; then
        if [ "$all_deleted" -eq 1 ]; then
            any_in_opened "$runtime_deleted" "$b" || why="base never reached the deleted code"
        else
            any_in_opened "$runtime_present" "$a1" || why="the After run opened none of the changed runtime files"
        fi
    fi
    if [ -z "$why" ] && [ "$cls" = fix ] && [ -n "$runtime_modified" ]; then
        any_in_opened "$runtime_modified" "$b" || why="base never reached the changed code"
    fi
    if [ -z "$why" ] && [ "$cls" = data ] && [ -z "$runtime_present" ]; then
        why="a deletions-only data PR leaves the After run nothing to read"
    fi
    if [ -z "$why" ] && [ "$cls" = data ]; then
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            in_opened "$p" "$a1" || in_opened "$p" "$a2" || why="data file $p was never opened by the After run"
        done <<EOF
$runtime_present
EOF
    fi
    if [ -n "$why" ]; then note_fail "$key: $why"; continue; fi

    case "$cls" in
        data) detail="after holds x2" ;;
        refactor) detail="before holds, after holds x2"; [ "$need_mutant" -eq 0 ] || detail="$detail, mutant fails" ;;
        *) detail="before fails, after holds x2" ;;
    esac
    pass_lines="$pass_lines$cls $key ($detail)$NL"
done <<EOF
$drivers
EOF

[ -z "$fail_msg" ] || finish fail "$classes" "$fail_msg"
[ -z "$unread_msg" ] || finish unread "$classes" "$unread_msg"
summary=$(printf '%s' "$pass_lines" | awk 'NF' | paste -sd';' - | sed 's/;/; /g')
finish pass "$classes" "verified: $summary $(( $(date +%s) - start )) s"
