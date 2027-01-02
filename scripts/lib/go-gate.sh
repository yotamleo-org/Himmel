#!/usr/bin/env bash
# go-gate.sh — shared predicates for the chief-GO merge gate.
#
# Extracted so merge-on-green.sh and block-unresolved-cr-merge.sh
# enforce the exact same rule instead of drifting. Before this, only
# merge-on-green.sh consulted `.locks/go/` — a chief-spawned worker that ran
# `gh pr merge` directly never consulted it at all, so the chief's GO was
# advisory on that path (PR #798 merged with no GO file anywhere).
#
# chief_worker() closes the outer half: the test for whether the
# caller's session IS a chief-spawned worker (HIMMEL_CONSOLE_LEG truthy) was
# hand-copied at merge-on-green.sh's _truthy(), block-unresolved-cr-merge.sh's
# gate 3, and go.sh's own inline check — byte-identical today, but nothing
# kept them that way. go_gate() below is reached only once chief_worker() has
# already said yes; call chief_worker() first — go_gate() does not re-check it.
#
# Both functions: sourceable from hooks and scripts, `return`-only (never
# `exit`), no `set -e` toggling. bash 3.2-safe.

if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C

# chief_worker — rc 0 for a chief worker (HIMMEL_CONSOLE_LEG), a judge (HIMMEL_CONSOLE_JUDGE), a signer session (HIMMEL_SIGNER) or a judge desk (HIMMEL_CONSOLE_JUDGE_NOVERDICT set, not 0); LEG, JUDGE and SIGNER are falsy only as empty, 0, false, off or no, case-insensitive, whitespace-stripped.
chief_worker() {
    { [ -n "${HIMMEL_CONSOLE_JUDGE_NOVERDICT+x}" ] && [ "$HIMMEL_CONSOLE_JUDGE_NOVERDICT" != 0 ]; } && return 0
    case "$(printf '%s' "${HIMMEL_CONSOLE_JUDGE:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in ''|0|false|off|no) ;; *) return 0 ;; esac
    case "$(printf '%s' "${HIMMEL_SIGNER:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in ''|0|false|off|no) ;; *) return 0 ;; esac; [ "$(agy_lane_role)" = worker ] && return 0
    case "$(printf '%s' "${HIMMEL_CONSOLE_LEG:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        ''|0|false|off|no) return 1 ;;
        *) return 0 ;;
    esac
}

_GO_AGY_CHIEF_HOME=1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae

_go_agy_exe() {
    local x
    x=$(readlink "$1/$2/exe" 2>/dev/null) || return 1
    printf '%s' "${x% (deleted)}"
}

_go_agy_kind() {
    local root="$1" pid="$2" exe="" comm="" base=""
    if exe=$(_go_agy_exe "$root" "$pid"); then
        base="${exe##*/}"
        [ "$base" = agy ] && { printf agy; return 0; }
        [ "$base" = claude ] && { printf claude; return 0; }
        case "$exe" in */claude/versions/*) printf claude; return 0 ;; esac
    fi
    IFS= read -r comm < "$root/$pid/comm" 2>/dev/null || comm=""
    if [ -z "$base" ] && [ "$comm" = agy ]; then printf agy; return 0; fi
    [ "$comm" = claude ] && { printf claude; return 0; }
    [ -z "$base" ] && base="$comm"
    [ "$base" = t3code ] && { printf t3code; return 0; }
    printf other
}

_go_agy_env_has() {
    local kv
    while IFS= read -r -d '' kv || [ -n "$kv" ]; do
        case "$1" in
            leg) case "$kv" in HIMMEL_CONSOLE_LEG=?*) return 0 ;; esac ;;
            marker) [ "$kv" = HIMMEL_CONSOLE=1 ] && return 0 ;;
        esac
    done < "$2" 2>/dev/null
    return 1
}

_go_agy_home_ok() {
    local tok prev="" ok=1
    while IFS= read -r -d '' tok || [ -n "$tok" ]; do
        [ "$prev" = --gemini-dir ] && [ "${tok##*/}" = "$_GO_AGY_CHIEF_HOME" ] && ok=0
        prev="$tok"
    done < "$1" 2>/dev/null  # read-sink-ok: $1 is only ever a /proc/<pid>/cmdline path built by _go_agy_role_at, parsed for --gemini-dir, never emitted
    return "$ok"
}

_go_agy_role_at() {
    local root="$1" pid="$2" n=0 ppid="" st="" i o=-1
    local pids=() kinds=()
    while :; do
        n=$((n + 1))
        ppid=""
        { st=$(<"$root/$pid/status"); } 2>/dev/null || { printf worker; return 0; }
        case "$st" in
            *$'\n'PPid:*) ppid="${st#*$'\n'PPid:}"; ppid="${ppid%%$'\n'*}"; ppid="${ppid//[[:space:]]/}" ;;
        esac
        case "$ppid" in ''|*[!0-9]*) printf worker; return 0 ;; esac
        pids[n]="$pid"
        kinds[n]=$(_go_agy_kind "$root" "$pid")
        if [ "$pid" = 1 ] || [ "$ppid" = 0 ]; then break; fi
        if [ "$n" -ge 64 ]; then printf worker; return 0; fi
        pid="$ppid"
    done
    for ((i = 1; i <= n; i++)); do
        [ "${kinds[i]}" = agy ] && o=$i
    done
    if [ "$o" -lt 0 ]; then printf none; return 0; fi
    [ "$o" -lt "$n" ] || { printf worker; return 0; }
    [ "${kinds[o + 1]}" = t3code ] || { printf worker; return 0; }
    _go_agy_home_ok "$root/${pids[o]}/cmdline" || { printf worker; return 0; }
    _go_agy_env_has marker "$root/${pids[o]}/environ" || { printf worker; return 0; }
    for ((i = o + 1; i <= n; i++)); do
        case "${kinds[i]}" in agy|claude) printf worker; return 0 ;; esac
    done
    for ((i = 1; i <= o; i++)); do
        case "${kinds[i]}" in
            agy|claude)
                [ -r "$root/${pids[i]}/environ" ] || { printf worker; return 0; }
                ! _go_agy_env_has leg "$root/${pids[i]}/environ" || { printf worker; return 0; }
                ;;
        esac
    done
    printf chief
}

_go_agy_role_ps() {
    local psc="$1" pid="$2" n=0 out="" ppid="" comm=""
    while [ "$n" -lt 64 ]; do
        n=$((n + 1))
        out=$("$psc" -o ppid=,comm= -p "$pid" 2>/dev/null) || { printf none; return 0; }
        out="${out#"${out%%[![:space:]]*}"}"
        ppid="${out%%[[:space:]]*}"
        comm="${out#"$ppid"}"
        comm="${comm#"${comm%%[![:space:]]*}"}"
        comm="${comm##*/}"
        [ "$comm" = agy ] && { printf worker; return 0; }
        case "$ppid" in ''|*[!0-9]*) printf none; return 0 ;; esac
        if [ "$pid" = 1 ] || [ "$ppid" = 0 ]; then printf none; return 0; fi
        pid="$ppid"
    done
    printf worker
}

agy_lane_role() {
    if [ -d /proc/self ]; then
        _go_agy_role_at /proc "${BASHPID:-$$}"
    else
        _go_agy_role_ps /bin/ps "${BASHPID:-$$}"
    fi
}

chief_nearest_ok() {
    local pid="${BASHPID:-$$}" n=0 count=0 below="" st ppid kind exe comm
    [ -d /proc/self ] || { printf 0; return 0; } # gnu-ok: the chief proof walks /proc; without it no chief passes
    while :; do
        n=$((n + 1))
        [ "$n" -le 64 ] || { printf 0; return 0; }
        { st=$(<"/proc/$pid/status"); } 2>/dev/null || { printf 0; return 0; } # gnu-ok: reached only where /proc exists
        ppid=""
        case "$st" in
            *$'\n'PPid:*) ppid="${st#*$'\n'PPid:}"; ppid="${ppid%%$'\n'*}"; ppid="${ppid//[[:space:]]/}" ;;
        esac
        case "$ppid" in '' | *[!0-9]*) printf 0; return 0 ;; esac
        kind=$(_go_agy_kind /proc "$pid")
        if [ "$below" = claude ] && [ "$kind" != t3code ]; then printf 0; return 0; fi
        below="$kind"
        case "$kind" in
            agy | claude) count=$((count + 1)) ;;
            other)
                exe=$(_go_agy_exe /proc "$pid") || exe=""
                IFS= read -r comm < "/proc/$pid/comm" 2>/dev/null || comm="" # gnu-ok: reached only where /proc exists
                if [ "${exe##*/}" = codex ] || [ "$comm" = codex ]; then count=$((count + 1)); fi ;;
        esac
        if [ "$pid" = 1 ] || [ "$ppid" = 0 ]; then break; fi
        pid="$ppid"
    done
    if [ "$count" = 1 ] && [ "$below" != claude ]; then printf 1; else printf 0; fi
}

go_head_nogo() {
    local LC_ALL=C qids q sset t oldest="" named="" rf cf frc tmpd hl
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    [ -n "$qids" ] || { go_nogo_after "$1" "$2" "$3" "$4"; return; }
    tmpd=$(mktemp -d -t go-head-nogo.XXXXXX) || { printf 'cannot make a scratch directory to read the verdicts of PR %s\n' "$2"; return 2; }  # prim-ok: a sourced lib for go.sh and merge-on-green.sh, neither of which loads prim.sh
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        if ! mkdir "$tmpd/$q"; then rm -rf "$tmpd"; printf 'cannot stage the verdicts of %s\n' "$q"; return 2; fi
        for rf in "$1/$q"/*.md; do
            [ -e "$rf" ] || continue
            cf="$tmpd/$q/${rf##*/}"
            if ! cp "$rf" "$cf"; then rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2; fi
            frc=0; hl=$(go_header_lines "$cf") && { grep -qxE -e "pr: ${2}" <<< "$hl" || frc=$?; } || frc=2
            case "$frc" in
                0) ;;
                1) rm -f "$cf" || { rm -rf "$tmpd"; printf 'cannot set aside the verdict %s of another PR\n' "$rf"; return 2; } ;;
                *) rm -rf "$tmpd"; printf 'cannot read the verdict %s\n' "$rf"; return 2 ;;
            esac
        done
        sset=$(go_supersede_of "$tmpd/$q" "$4" "$5") || { rm -rf "$tmpd"; printf '%s\n' "$sset"; return 2; }
        [ -n "$sset" ] || continue
        t=${sset%%$'\n'*}
        if [ -z "$oldest" ] || [[ $t < $oldest ]]; then oldest=$t; fi
        named="$named${sset#*$'\n'}"$'\n'
    done <<< "$qids"
    rm -rf "$tmpd"
    if [ -z "$oldest" ]; then
        go_nogo_after "$1" "$2" "$3" "$4"
        return
    fi
    sset="$oldest"$'\n'"$named"
    go_nogo_after "$1" "$2" "$3" "$4" "$sset" "$5"
}

_GO_GATE_DIR=$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)

go_gate() {
    local reason="" rc=0
    reason=$(_go_gate_verify "$@") || rc=$?
    if [ "$rc" -eq 0 ]; then
        case "$1" in br-*) return 0 ;; esac
        reason=$(_go_gate_nogo "$@") || rc=$?
    fi
    [ "$rc" -eq 0 ] || [ -z "$reason" ] || printf '%s\n' "$reason"
    return "$rc"
}

_go_gate_nogo() (
    LC_ALL=C
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES GIT_CONFIG GIT_OBJECT_DIRECTORY
    pr="$1" sha="$2" root="$3" nwo="$4" ng_lib="$_GO_GATE_DIR" ng_nwo=""
    refuse() {
        printf 'PR #%s at %s: %s, so a judge NO-GO at this head cannot be ruled out; fix that and re-run, or send BLOCKED to your chief.\n' "$pr" "$sha" "$1"
        exit 2
    }
    if [ -n "${HIMMEL_REPO:-}" ] && [ -d "$HIMMEL_REPO/scripts/lib" ] && ! _go_in_harness "$ng_lib" "$HIMMEL_REPO"; then
        ng_anchor="$HIMMEL_REPO"
    else
        ng_anchor="$ng_lib/../.."
    fi
    ng_anchor=$(CDPATH='' cd -- "$ng_anchor" 2>/dev/null && pwd -P) || refuse "the harness checkout cannot be resolved"
    found=$(find -L "$root" -mindepth 3 -maxdepth 3 -name verdicts 2>/dev/null) || refuse "the handover root $root cannot be searched for verdict folders"
    [ -n "$found" ] || exit 0
    want=$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]') || refuse "the repository name $nwo cannot be lower-cased"
    cwd_repo=""
    common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && cwd_repo=$(dirname "$common")
    own=$(go_origin_slug "$ng_anchor") || refuse "the origin of $ng_anchor cannot be read, so himmel cannot be told from an adopted repository"
    if [ "$own" = "$want" ]; then
        scope=$(go_verdict_scope "$ng_anchor") || scope=""
        at="$ng_anchor"
        [ -z "$cwd_repo" ] || ! _go_in_harness "$cwd_repo" "$ng_anchor" || at="$cwd_repo"
    else
        urls=$(git -C "$ng_anchor" config --get-regexp '^remote\..*\.url$') || refuse "the remotes of $ng_anchor cannot be read"
        urls=$(printf '%s' "$urls" | LC_ALL=C tr '[:upper:]' '[:lower:]') || refuse "the remotes of $ng_anchor cannot be lower-cased"
        while read -r _ url; do
            url=${url%/}; url=${url%.git}
            case "$url" in */"$want"|*:"$want") refuse "$nwo is a remote of $ng_anchor but not its origin, so himmel cannot be told from an adopted repository" ;; esac
        done <<< "$urls"
        ! git -C "$ng_anchor" cat-file -e "$sha^{commit}" 2>/dev/null \
            || refuse "$nwo is not the origin of $ng_anchor but the head is a commit there, so himmel cannot be told from an adopted repository"
        scope=$(go_verdict_scope "$ng_anchor" "$nwo") || scope=""
        at="${cwd_repo:-$ng_anchor}"
        ng_nwo=$nwo
    fi
    [ -n "$scope" ] || refuse "the verdict scope for $nwo cannot be resolved"
    rc=0
    why=$(go_nogo_pair "$root" "$scope" "$pr" "$at" "$sha" "$ng_anchor" "$ng_nwo") || rc=$?
    case "$rc" in
        0) return 0 ;;
        1) printf 'PR #%s at %s: %s — the GO does not stand over a judge NO-GO; send READY to your chief for a new judge round.\n' "$pr" "$sha" "$why"
           return 2 ;;
        *) refuse "$why" ;;
    esac
)

_go_gate_verify() {
    local LC_ALL=C
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4"
    local go_file="${go_root:-<unresolved handover root>}/.locks/go/$pr_num.$head_sha"
    local body="" want="" got="" trust="" contract="" what="PR #$1"
    case "$pr_num" in
        br-?*)
            what="change $pr_num"
            case "${pr_num#br-}" in *[!a-z0-9._-]*) pr_num="" ;; esac ;;
        ''|*[!0-9]*) pr_num="" ;;
    esac
    if [ -z "$pr_num" ]; then
        printf 'change id '"'"'%s'"'"' is neither a PR number nor a br-<branch> id (^([0-9]+|br-[a-z0-9._-]+)$) — refusing; no GO can be matched to it.\n' "$1"
        return 2
    fi
    if [ -n "$go_root" ]; then body=$(cat "$go_file" 2>/dev/null) || body=""; fi
    if [ -z "$go_root" ] || ! grep -qxF "head=$head_sha" <<< "$body"; then
        printf '%s at %s has no chief GO (%s) — this is a chief-spawned worker; send READY to your chief and wait for GO; a GO for an older head is stale, never reuse it.\n' "$what" "$head_sha" "$go_file"
        return 2
    fi
    trust=$(printf '%s\n' "$body" | sed -n 's/^trust-reviewed=//p' | head -n 1)
    contract=$(printf '%s\n' "$body" | sed -n 's/^contract=//p' | head -n 1)
    case "$contract" in
        ''|yes|no) ;;
        *)
            printf '%s at %s: the GO file (%s) carries contract=%s, which is neither yes nor no — not written by the chief'"'"'s go.sh; send BLOCKED to your console: the chief re-runs go.sh %s %s.\n' "$what" "$head_sha" "$go_file" "$contract" "$pr_num" "$head_sha"
            return 2 ;;
    esac
    if ! want=$(go_mac "$pr_num" "$head_sha" "$nwo" "$trust" "$contract"); then
        printf '%s at %s: cannot verify the chief GO (%s) — no readable GO key at %s, or openssl is missing; send BLOCKED to your chief (the chief re-runs go.sh, which mints the key).\n' "$what" "$head_sha" "$go_file" "$(go_key_file)"
        return 2
    fi
    got=$(printf '%s\n' "$body" | sed -n 's/^mac=//p' | head -n 1)
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
        printf '%s at %s: the GO file (%s) has no/invalid mac — not written by the chief'"'"'s go.sh (or written before GO files carried a mac); send BLOCKED to your console: the chief re-runs go.sh %s %s.\n' "$what" "$head_sha" "$go_file" "$pr_num" "$head_sha"
        return 2
    fi
    printf '%s\n' "$trust"
}

go_gate_contract() {
    local LC_ALL=C pr_num="$1" head_sha="$2" go_root="$3" nwo="$4" body="" trust="" contract="" want="" got=""
    [ -n "$go_root" ] || return 2
    case "$pr_num" in ''|*[!0-9]*) return 2 ;; esac
    body=$(cat "$go_root/.locks/go/$pr_num.$head_sha" 2>/dev/null) || return 2
    grep -qxF "head=$head_sha" <<< "$body" || return 2
    trust=$(printf '%s\n' "$body" | sed -n 's/^trust-reviewed=//p' | head -n 1)
    contract=$(printf '%s\n' "$body" | sed -n 's/^contract=//p' | head -n 1)
    case "$contract" in ''|yes|no) ;; *) return 2 ;; esac
    want=$(go_mac "$pr_num" "$head_sha" "$nwo" "$trust" "$contract") || return 2
    got=$(printf '%s\n' "$body" | sed -n 's/^mac=//p' | head -n 1)
    [ -n "$got" ] && [ "$got" = "$want" ] || return 2
    printf '%s\n' "${contract:-legacy}"
}

go_trust_id_ok() {
    local LC_ALL=C
    case "$1" in ''|*[!A-Za-z0-9._:-]*) return 1 ;; esac
    [ "${#1}" -le 128 ]
}

go_trust_gate() {
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4" reason="" trust="" what="PR #$1"
    local go_file="${go_root:-<unresolved handover root>}/.locks/go/$pr_num.$head_sha"
    case "$pr_num" in br-*) what="change $pr_num" ;; esac
    if ! trust=$(_go_gate_verify "$pr_num" "$head_sha" "$go_root" "$nwo"); then
        reason=$trust
        printf '%s\n' "${reason:-$what at $head_sha: no valid chief GO ($go_file)}"
        return 2
    fi
    if ! go_trust_id_ok "$trust"; then
        printf '%s at %s touches a CI trust path, and its GO (%s) is not trust-reviewed — an independent judge must review the trust-path change; send READY to your chief, which grants it with go.sh --trust-reviewed <reviewer-id> %s %s.\n' "$what" "$head_sha" "$go_file" "$pr_num" "$head_sha"
        return 2
    fi
    printf '%s\n' "$trust"
}

go_fixred_file() {
    printf '%s/.locks/go/fix-main-red.%s.%s.%s\n' "$1" "$2" "$3" "$4"
}

go_fixred_gate() {
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4" run_id="$5"
    local go_file body="" want="" got=""
    go_file=$(go_fixred_file "${go_root:-<unresolved handover root>}" "$pr_num" "$head_sha" "$run_id")
    case "$run_id" in
        ''|*[!0-9]*)
            printf 'no valid red run id (got %s), so no fix-GO can be matched.\n' "'$run_id'"
            return 2 ;;
    esac
    if [ -n "$go_root" ]; then body=$(cat "$go_file" 2>/dev/null) || body=""; fi
    if [ -z "$go_root" ] || [ -z "$nwo" ] \
            || ! grep -qxF "head=$head_sha" <<< "$body" \
            || ! grep -qxF "fix-main-red-run=$run_id" <<< "$body"; then
        printf 'PR #%s at %s has no fix-GO for red run %s (%s).\n' "$pr_num" "$head_sha" "$run_id" "$go_file"
        return 2
    fi
    want=$(go_msg_mac himmel-go-fixred-v1 "$nwo|$pr_num|$head_sha|$run_id") || {
        printf 'PR #%s at %s: cannot verify the fix-GO (%s) — no readable GO key, or openssl is missing.\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    }
    got=$(printf '%s\n' "$body" | sed -n 's/^mac=//p' | head -n 1)
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
        printf 'PR #%s at %s: the fix-GO (%s) has no/invalid mac — not written by the chief'"'"'s go.sh --fix-main-red.\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    fi
}

go_takeback_file() {
    printf '%s/.locks/go/take-back.%s.%s\n' "$1" "$2" "$3"
}

go_takeback_gate() {
    local pr_num="$1" head_sha="$2" go_root="$3" nwo="$4"
    local go_file body="" merged="" why="" want="" got=""
    go_file=$(go_takeback_file "${go_root:-<unresolved handover root>}" "$pr_num" "$head_sha")
    if [ -n "$go_root" ]; then body=$(cat "$go_file" 2>/dev/null) || body=""; fi
    merged=$(sed -n 's/^take-back=//p' <<< "$body")
    why=$(sed -n 's/^why=//p' <<< "$body")
    if [ -z "$go_root" ] || [ -z "$nwo" ] || [ -z "$why" ] || ! [[ $merged =~ ^[1-9][0-9]*$ ]] \
            || ! grep -qxF "pr=$pr_num" <<< "$body" || ! grep -qxF "head=$head_sha" <<< "$body"; then
        printf 'PR #%s at %s has no take-back approval (%s).\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    fi
    want=$(go_msg_mac himmel-go-takeback-v1 "$nwo|$pr_num|$head_sha|$merged|$why") || {
        printf 'PR #%s at %s: cannot verify the take-back approval (%s).\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    }
    got=$(sed -n 's/^mac=//p' <<< "$body")
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
        printf 'PR #%s at %s: the take-back approval (%s) was not written by go.sh --take-back.\n' "$pr_num" "$head_sha" "$go_file"
        return 2
    fi
    printf '%s\n' "$merged"
}

go_origin_slug() (
    local url slug host LC_ALL=C
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || exit 1
    url=$(git_clean -C "$1" remote get-url origin 2>/dev/null) || exit 1
    slug=$(printf '%s' "$url" | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git/?$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')
    [[ $url =~ ^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/) && $slug =~ ^[a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*$ ]] || exit 1
    if [ "${2:-}" = --qualified ]; then
        host=${url#*://}; host=${host%%/*}; host=${host##*@}; host=${host%%:*}
        [[ $host =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || exit 1
        printf '%s/' "$host" | LC_ALL=C tr '[:upper:]' '[:lower:]'
    fi
    printf '%s\n' "$slug"
)

go_branch_records() {
    local files f hdr rc=0 hits="" nul
    [ ! -L "$1" ] || return 2
    [ -e "$1" ] || return 0
    [ -d "$1" ] || return 2
    files=$(grep -rl --include='*.md' -e '^branch: ' "$1") || rc=$?
    [ "$rc" -le 1 ] || return 2
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        case "${f#"$1"/}" in */*/*) continue ;; */*) ;; *) continue ;; esac
        hits+=$f$'\n'
    done <<< "$files"
    [ -n "$hits" ] || return 0
    nul=$(set -o pipefail; printf '%s' "$hits" | tr '\n' '\0' | xargs -0 cat | LC_ALL=C tr -cd '\000' | wc -c) || return 2
    if [ "$nul" -ne 0 ]; then
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            hdr=$(go_header_lines "$f") || return 2
            grep -q '^branch: ' <<< "$hdr" || continue
            grep -q '^pr: ' <<< "$hdr" && continue
            printf '%s\n' "$f"
        done <<< "$hits"
        return 0
    fi
    printf '%s' "$hits" | awk '{
        f = $0; p = 0; d = 0; b = 0; pr = 0
        while (!d && (r = (getline < f)) > 0) {
            gsub(/\r/, "")
            if ($0 ~ /^## Verdict[[:space:]]*$/ && !p) { p = 1; continue }
            if (p == 1 && NF) { p = 2; continue }
            if (p == 2) { if (NF) d = 1; p = 3; continue }
            if (p == 3) {
                if (!NF) { d = 1; continue }
                if ($0 ~ /^branch: /) b = 1
                if ($0 ~ /^pr: /) pr = 1
            }
        }
        if (r < 0) exit 2
        close(f)
        if (b && !pr) print f
    }' 2>/dev/null || return 2
}

_go_branch_candidates() {
    local f text want sealed LC_ALL=C
    want=$'\n'"branch: $2"$'\n'
    sealed=$'\n''mac: [0-9a-f]{64}'$'\n''$'
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        text=""
        if IFS= read -r -d '' text 2>/dev/null < "$f"; then printf '%s\n' "$f"; continue; fi
        text=${text//$'\r'/}
        if [[ ! ${text: -71} =~ $sealed || $'\n'$text == *"$want"* ]]; then printf '%s\n' "$f"; fi
    done <<< "$1"
}

go_import_branch_nogos() (
    local files f snap hdr line q name dest target digest import_tmp="" mac
    set -o pipefail
    if [ "$#" -ge 6 ]; then files=$6
    else files=$(go_branch_records "$1") || exit 2; fi
    files=$(_go_branch_candidates "$files" "$3") || exit 2
    trap '[ -z "$import_tmp" ] || rm -f "$import_tmp"' EXIT
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        go_verdict_snapshot "$f" || exit 2
        snap=$GO_VERDICT_SNAP
        hdr=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || exit 2
        grep -qxF "branch: $3" <<< "$hdr" || continue
        grep -q '^pr: ' <<< "$hdr" && continue
        line=$(printf '%s' "$snap" | go_verdict_line /dev/stdin) || exit 2
        case "$line" in '**GO** '*) continue ;; '**NO-GO** '*) ;; *) exit 2 ;; esac
        q=${f%/*}; q=${q##*/}; name=${f##*/}; name=${name%.md}
        go_verdict_mac_ok_text "$snap" "$4" "$q" "$name" || exit 2
        digest=$(printf '%s' "$snap" | go_record_sha256) || exit 2
        dest="import-pr$2-$name"
        if [ "${5:-}" = --lane ]; then
            dest="import-pr$2-$q"
            [ "$name" = lane ] || dest="$dest-$name"
            q="lane-pr$2"
            [ ! -L "$1/$q" ] || exit 2
            mkdir -p "$1/$q" || exit 2
        fi
        target="$1/$q/$dest.md"
        [ ! -L "$target" ] || exit 2
        if [ -e "$target" ]; then
            go_verdict_mac_ok "$target" "$4" "$q" "$dest" || exit 2
            hdr=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || exit 2
            grep -qxF "imported-source-sha256: $digest" <<< "$hdr" && continue
            grep -qxF "imported-from: $name.md" <<< "$hdr" || exit 2
        fi
        import_tmp=$(mktemp "$1/$q/.import.XXXXXX") || exit 2
        printf '%s' "$snap" | sed '$d' | awk -v pr="$2" -v src="$name.md" -v sha="$digest" '
            /^## Verdict$/ && !seen { seen=1 }
            seen == 1 && /^branch: / {
                print "pr: " pr
                print "imported-from: " src
                print "imported-source-sha256: " sha
                seen=2
            }
            { print }
            END { if (seen != 2) exit 1 }
        ' > "$import_tmp" || exit 2
        mac=$(go_verdict_mac "$4" "$q" "$dest" < "$import_tmp") || exit 2
        printf 'mac: %s\n' "$mac" >> "$import_tmp" || exit 2
        # prim-ok: staged bytes are signed before the record becomes visible
        mv -f "$import_tmp" "$target" || exit 2
        import_tmp=""
    done <<< "$files"
    exit 0
)

go_repo_bucket() (
    LC_ALL=C
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
    local common reponame bucket
    common=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 1
    reponame=$(basename "$(dirname "$common")")
    bucket=$(printf '%s' "$reponame" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
    [ -n "$bucket" ] || exit 1
    printf '%s' "$bucket"
)

go_verdict_scope() (
    LC_ALL=C
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
    local here slug bucket seg
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
    # shellcheck source=scripts/lib/load-dotenv.sh
    # shellcheck disable=SC1091
    . "$here/load-dotenv.sh" 2>/dev/null || exit 1
    # shellcheck source=scripts/lib/user-slug.sh
    # shellcheck disable=SC1091
    . "$here/user-slug.sh" 2>/dev/null || exit 1
    load_dotenv --root "$(_load_dotenv_primary_for "$1" 2>/dev/null)" USER_SLUG >/dev/null 2>&1 || true
    slug=$(cd "$1" 2>/dev/null && user_slug 2>/dev/null) || exit 1
    if [ -n "${2:-}" ]; then
        case "$2" in */*/*|*/) exit 1 ;; ?*/?*) ;; *) exit 1 ;; esac
        case "${2%%/*}" in *[!A-Za-z0-9-]*|-*|*-|*--*) exit 1 ;; esac
        bucket=$(printf '%s--%s' "${2%%/*}" "${2#*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
    else
        bucket=$(go_repo_bucket "$1") || exit 1
    fi
    for seg in "$slug" "$bucket"; do
        case "$seg" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*|*..*) exit 1 ;; esac
    done
    printf '%s/%s' "$slug" "$bucket"
)

# go_trust_verdict <go-root> <qid> <head-sha> <anchor> <pr> [<owner/name> [<checkout> [<word> [<base-sha>]]]]. Before
# go.sh signs a trust-reviewed GO, the judge it names must have ruled GO on that
# exact head. The verdict line is the first non-blank line under the `## Verdict`
# heading (docs/handover/verdict-template.md), and it parses only as exactly
#     **GO** for head `<40-hex sha>`   or   **NO-GO** for head `<40-hex sha>`
# (one trailing full stop allowed). rc 0 iff <qid> is a path segment
# ([A-Za-z0-9][A-Za-z0-9._-]*, so never `..` or a `/`), and across every *.md
# in <go-root>/<user>/<bucket>/verdicts/<qid>/ — ONLY the scope go_verdict_scope
# resolves for <anchor> (another user's or repo's verdict dir, which
# a judge there can write for any qid, never counts; an unresolved scope refuses)
# — no file is unparsed or unreadable whole (an unreadable, empty or
# NUL-bearing record refuses, never skips), none is NO-GO for <head-sha>, and at least one is GO for
# <head-sha>. A verdict for another head is ignored (an earlier round). Fail
# closed: a GO naming no head, trailing text, or no verdict line refuses. rc 2 =
# refused; rc 3 = a scoped carry refused with an explicit checkout. Reason on stdout. Read-only.
# A GO for <head-sha> also names its PR. write-verdict.sh writes
# `pr: <n>` as the second line after the verdict line (the line review-round.sh
# does not read), and the GO counts only when <n> equals <pr>: two PRs on one
# head are told apart, and a verdict file with no pr: line (written before this
# field existed) refuses, to be rewritten with write-verdict.sh --pr. A NO-GO
# vetoes whatever PR it names (it only narrows). An empty <pr> refuses.
# <owner/name> names an adopted repo: the scope is go_verdict_scope's for that
# repo, and a GO counts only when its header (the lines from pr: to the next
# blank line) carries `repo: <owner/name>`, which write-verdict.sh --repo writes.
# Without it a GO naming any repo refuses, so a record written for an adopted
# repo whose bucket matches the harness's never counts as the harness's.
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_trust_verdict() {
    # bracket ranges and case mapping must not follow the caller's locale
    local LC_ALL=C allow_audit=0 brec=""
    if [ "${1:-}" = "--allow-audit" ]; then
        allow_audit=1
        shift
    elif [ "${1:-}" = "--branch-record" ]; then
        brec="${2:-}"
        [ -n "$brec" ] || { printf 'no branch was given, so no branch verdict can be matched.\n'; return 2; }
        shift 2
    fi
    local root="$1" qid="$2" sha="$3" anchor="${4:-}" pr="${5:-}" nwo="${6:-}" checkout="${7:-}" base="${9:-}" f line word head go=0 carry=0 scope vpr vrepo name snap header
    local route_result
    case "$qid" in
        [A-Za-z0-9]*) ;;
        *) qid="" ;;
    esac
    case "$qid" in *[!A-Za-z0-9._-]*) qid="" ;; esac
    if [ -z "$qid" ]; then
        printf 'the trust id '"'"'%s'"'"' is not a judge qid ([A-Za-z0-9][A-Za-z0-9._-]*), so it names no verdicts/<qid>/ directory — pass the qid of the judge that ruled GO on this head.\n' "$2"
        return 2
    fi
    case "$qid" in
        dsk[0-9]*)
            printf 'the trust id '"'"'%s'"'"' is refused: a dsk qid is the judge desk'"'"'s and never merge trust.\n' "$qid"
            return 2 ;;
        go-pr-*)
            if [ "$allow_audit" -ne 1 ]; then
                printf 'the trust id '"'"'%s'"'"' is refused: a go-pr- qid is a chief persistence audit record and never merge trust.\n' "$qid"
                return 2
            fi ;;
    esac
    if [ -z "$anchor" ] || ! scope=$(go_verdict_scope "$anchor" "$nwo"); then
        printf 'cannot resolve this repo'"'"'s <user>/<bucket> verdict scope (USER_SLUG, or the primary checkout of '"'"'%s'"'"') — refusing rather than read every bucket'"'"'s verdicts/%s/.\n' "$anchor" "$qid"
        return 2
    fi
    case "$pr" in
        ''|0*|*[!0-9]*)
            if [ -z "$brec" ]; then
                printf 'no PR number was given (got '"'"'%s'"'"'), so no verdict can be matched to a PR.\n' "$pr"
                return 2
            fi ;;
    esac
    for f in "$root/$scope/verdicts/$qid"/*.md; do
        [ -f "$f" ] || continue
        if ! go_verdict_snapshot "$f"; then
            printf 'the verdict in %s cannot be read whole (unreadable, empty or holds a NUL byte) — refusing rather than skip a record that may be a NO-GO.\n' "$f"
            return 2
        fi
        snap=$GO_VERDICT_SNAP
        line=$(printf '%s' "$snap" | go_verdict_line /dev/stdin)
        word=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `[0-9a-f]{40}`\.?$/\1/p')
        head=$(printf '%s\n' "$line" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\2/p')
        if [ -z "$word" ] || [ -z "$head" ]; then
            printf 'the verdict in %s does not parse (first line under ## Verdict: '"'"'%s'"'"'; expected **GO** for head `<sha>`) — refusing rather than guess.\n' "$f" "$line"
            return 2
        fi
        [ "$head" = "$sha" ] || continue
        if [ "$word" != "GO" ]; then
            printf 'the verdict in %s is NO-GO for head %s.\n' "$f" "$sha"
            return 2
        fi
        name=${f##*/}; name=${name%.md}
        if ! go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name"; then
            printf 'the verdict in %s carries no valid mac — only a record written by write-verdict.sh counts; the judge rewrites it.\n' "$f"
            return 2
        fi
        if grep -qE '^delta-(scope|from): ' <<< "$snap"; then
            printf 'the verdict in %s is a post-cap scope record (delta-scope:/delta-from:), not merge trust — pass the qid of a judge that ruled GO on the PR itself.\n' "$f"
            return 2
        fi
        vpr=$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR == n { print; exit }' \
            | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p')
        if [ -n "$brec" ]; then
            header=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || return 2
            if grep -q '^pr: ' <<< "$header" || ! grep -qxF "branch: $brec" <<< "$header"; then continue; fi
        elif [ -z "$vpr" ]; then
            if [ -n "$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; if (index($0, "branch: ") == 1) { print; exit } }')" ]; then
                continue
            fi
            printf 'the verdict in %s names no PR (no pr: line after the verdict line) — the judge rewrites it with write-verdict.sh --pr %s.\n' "$f" "$pr"
            return 2
        fi
        if [ -z "$brec" ] && [ "$vpr" != "$pr" ]; then
            printf 'the verdict in %s names PR #%s, not PR #%s.\n' "$f" "$vpr" "$pr"
            return 2
        fi
        vrepo=$(printf '%s' "$snap" | tr -d '\r' | awk '/^## Verdict[[:space:]]*$/ { p = 1; next } p && NF && !n { n = NR + 2; next } n && NR >= n { if (!NF) exit; if (sub(/^repo: /, "")) { print; exit } }')
        if [ "$vrepo" != "$nwo" ]; then
            printf 'the verdict in %s is for repo '"'"'%s'"'"', not '"'"'%s'"'"' (empty: the harness repo itself) - the judge writes it with write-verdict.sh --repo <owner/name> for an adopted repo, without it otherwise.\n' "$f" "$vrepo" "$nwo"
            return 2
        fi
        header=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || return 2
        if grep -qx 'delta: no-op' <<< "$header"; then
            case "$qid" in
                lane-pr*) printf 'the record is a no-op carry\n'; return 2 ;;
                go-pr-*) printf 'a derivative verdict is not an audit ruling.\n'; return 2 ;;
            esac
            carry=1
            continue
        fi
        if ! route_result=$(go_check_verdict_route "$snap" "$anchor" "$sha" "$qid" "" "$checkout" "" "${8:-}"); then
            printf '%s\n' "$route_result"
            return 2
        fi
        go=1
    done
    [ "$go" -ne 1 ] || return 0
    if [ "$carry" -eq 1 ]; then
        if [ -z "$checkout" ]; then
            printf 'a derivative carry requires an authoritative checkout.\n'
            return 2
        fi
        go_noop_carry "$root/$scope/verdicts" "$qid" "$pr" "$checkout" "$sha" "$root" "$anchor" "$nwo" "" "${8:-}" "$base" || return 3
        return 0
    fi
    printf 'no verdict under %s/%s/verdicts/%s/ rules **GO** for head `%s` — the judge writes that verdict before a trust-reviewed GO.\n' "$root" "$scope" "$qid" "$sha"
    return 2
}

go_verdict_line() {
    local l
    l=$(awk 'd { next } { gsub(/\r/, "") } /^## Verdict[[:space:]]*$/ { p = 1; next } p && NF { print; d = 1 }' "$1" 2>/dev/null) || return 2
    printf '%s\n' "$l"
}

go_pr_qids() {
    local cand crc=0 vpath rel q out="" cr=$'\r'
    [ -d "$1" ] || return 0
    cand=$(grep -rlE --include='*.md' -e "^pr: ${2}${cr}?\$|for head \`${3}\`" "$1" 2>/dev/null) || crc=$?
    if [ "$crc" -gt 1 ]; then
        printf 'cannot read the verdict directory %s (grep exit %s)\n' "$1" "$crc"
        return 2
    fi
    while IFS= read -r vpath; do
        [ -n "$vpath" ] || continue
        rel=${vpath#"$1"/}
        case "$rel" in */*/*) continue ;; esac
        q=${rel%%/*}
        case "$q" in go-pr-*|dsk[0-9]*) continue ;; esac
        out="$out$q"$'\n'
    done <<< "$cand"
    [ -z "$out" ] || printf '%s' "$out" | LC_ALL=C sort -u
}

go_noop_chain() {
    local h="$3" n f hops=0 seen=" $3 " out="" cr=$'\r'
    while :; do
        f="$1/$2/delta-noop-$h.md"
        [ -e "$f" ] || break
        if [ ! -f "$f" ] || [ ! -r "$f" ] || ! n=$(sed -nE "s/^delta-judged: ([0-9a-f]{40})${cr}?\$/\\1/p" "$f" 2>/dev/null); then
            printf 'cannot read the delta no-op record %s, so the judged head it rests on is unknown\n' "$f"
            return 2
        fi
        n=${n%%$'\n'*}
        [ -n "$n" ] || break
        hops=$((hops + 1))
        if [ "$hops" -gt 8 ]; then
            printf 'the delta no-op records of %s under %s chain past 8 hops: a chain that long needs a judge\n' "$2" "${3:0:8}"
            return 2
        fi
        case "$seen" in
            *" $n "*)
                printf 'the delta no-op records of %s under %s form a cycle at %s\n' "$2" "${3:0:8}" "${n:0:8}"
                return 2 ;;
        esac
        out="$out$h $n"$'\n'
        seen="$seen$n "; h=$n
    done
    printf '%s%s -\n' "$out" "$h"
}

go_written_at() {
    local t
    t=$(awk 'd { next } { sub(/\r$/, "") } /^## Verdict[[:space:]]*$/ { d = 1; next } /^written-at: / { print substr($0, 13); d = 1 }' "$1" 2>/dev/null) || return 2
    [[ $t =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && printf '%s\n' "$t"
    return 0
}

go_header_lines() {
    local h
    h=$(set -o pipefail; { LC_ALL=C tr '\000\001' '\001\002' < "$1" | awk 'd { next } { gsub(/\r/, "") } /^## Verdict[[:space:]]*$/ && !p { p = 1; next } p == 1 && NF { p = 2; next } p == 2 { if (NF) d = 1; p = 3; next } p == 3 { if (!NF) { d = 1; next } print }' | LC_ALL=C tr -d '\001'; } 2>/dev/null) || return 2
    [ -z "$h" ] || printf '%s\n' "$h"
}

# shellcheck disable=SC2034  # read by auto-go.sh and chief-duty-sweep.sh, which source this file
GO_JUDGE_PENDING_STALE_SECS=3600

go_judge_pending_file() {
    printf '%s/judge-pending/%s.%s.%s\n' "$1" "$2" "$3" "$4"
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_judge_pending() {
    local LC_ALL=C
    local dir="$1/judge-pending" pr="$2" head="$3" now="$4"
    local m body mq mp mh mat mep mspec f hl vl wa answered re
    case "$pr" in ''|0*|*[!0-9]*) printf 'go_judge_pending: no PR number (got %s)\n' "'$pr'"; return 2 ;; esac
    [[ $head =~ ^[0-9a-f]{40}$ ]] || { printf 'go_judge_pending: no 40-hex head (got %s)\n' "'$head'"; return 2; }
    case "$now" in ''|*[!0-9]*) printf 'go_judge_pending: no epoch now (got %s)\n' "'$now'"; return 2 ;; esac
    re='^\*\*(GO|NO-GO)\*\* for head `'"$head"'`\.?$'
    if [ -L "$dir" ]; then
        printf 'the judge-pending directory %s is a symlink\n' "$dir"
        return 2
    fi
    if [ ! -e "$dir" ]; then
        m=$dir
        while [ ! -e "$m" ] && [ "$m" != "${m%/*}" ] && [ -n "${m%/*}" ]; do m=${m%/*}; done
        [ -x "$m" ] && return 0
        printf 'cannot search %s, so whether %s holds a judge-pending marker is unknown\n' "$m" "$dir"
        return 2
    fi
    if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
        printf 'cannot read the judge-pending directory %s\n' "$dir"
        return 2
    fi
    for m in "$dir/$pr.$head".*; do
        [ -e "$m" ] || [ -L "$m" ] || continue
        if [ -L "$m" ] || [ ! -f "$m" ]; then
            printf 'the judge-pending marker %s is a symlink or not a file\n' "$m"
            return 2
        fi
        if ! body=$(cat "$m" 2>/dev/null); then
            printf 'cannot read the judge-pending marker %s\n' "$m"
            return 2
        fi
        mq=$(printf '%s\n' "$body" | sed -n 's/^qid: //p')
        mp=$(printf '%s\n' "$body" | sed -n 's/^pr: //p')
        mh=$(printf '%s\n' "$body" | sed -n 's/^head: //p')
        mat=$(printf '%s\n' "$body" | sed -n 's/^dispatched-at: //p')
        mep=$(printf '%s\n' "$body" | sed -n 's/^dispatched-epoch: //p')
        mspec=$(printf '%s\n' "$body" | sed -n 's/^spec: //p')
        if ! [[ $mq =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || [ "$mp" != "$pr" ] || [ "$mh" != "$head" ] \
                || [ "${m##*/}" != "$pr.$head.$mq" ] \
                || ! [[ $mat =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
                || ! [[ $mep =~ ^[0-9]{1,12}$ ]] || [ -z "$mspec" ]; then
            printf 'the judge-pending marker %s does not parse or disagrees with its name\n' "$m"
            return 2
        fi
        answered=0
        for f in "$1/verdicts/$mq"/*.md; do
            [ -f "$f" ] || continue
            go_verdict_snapshot "$f" || continue
            hl=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || continue
            case $'\n'"$hl"$'\n' in *$'\n''delta: no-op'$'\n'*|*$'\n''bound-from: '*) continue ;; esac
            grep -qxF "pr: $pr" <<< "$hl" || continue
            vl=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) || continue
            [[ $vl =~ $re ]] || continue
            wa=$(printf '%s' "$GO_VERDICT_SNAP" | go_written_at /dev/stdin) || continue
            [ -n "$wa" ] || continue
            [[ $wa > $mat ]] || continue
            answered=1
            break
        done
        [ "$answered" -eq 1 ] || printf '%s %s %s %s\n' "$mq" "$mat" "$((now - 10#$mep))" "$mspec"
    done
    return 0
}

_go_scrub() {
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" 2>/dev/null && git_env_scrub && return 0
    printf 'cannot load scripts/lib/git-clean.sh, so no commit order can be read\n'
    return 2
}

_go_real_go_at() {
    _go_newest_real_go "$1" "$2" "$3" "$4" || { printf '%s\n' "$GO_NRG_OUT"; return 2; }
    [ -n "$GO_NRG_OUT" ] || return 1
    case $'\n'"${GO_NRG_SNAP//$'\r'/}" in
        *$'\n''delta: no-op'*|*$'\n''bound-from: '*|*$'\n''delta-scope: '*|*$'\n''delta-from: '*)
            printf 'cannot tell whether the GO of %s for head %s is a judged one\n' "${1##*/}" "${2:0:8}"
            return 2 ;;
    esac
    return 0
}

_go_no_scope() {
    local r f l s own=0 bad=0; r=$(go_noop_chain "$1" "$2" "$3") || bad=1; r=${r##*$'\n'}
    for f in "$1/$2"/*.md; do
        [ -f "$f" ] || continue
        go_verdict_snapshot "$f" && l=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) || return 1
        s=0; case $'\n'"$GO_VERDICT_SNAP" in *$'\n''delta-scope: '*|*$'\n''delta-from: '*) s=1 ;; esac
        case "$l" in
            *" for head \`$3\`"*) [ "$s" -eq 0 ] && l=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || return 1; case $'\n'"$l"$'\n' in *$'\n''delta: no-op'$'\n'*) ;; *$'\n''pr: '*) own=1 ;; esac ;;
            *" for head \`${r%% *}\`"*) [ "$s" -eq 0 ] || bad=1 ;; esac
    done
    [ "$own" -eq 1 ] || [ "$bad" -eq 0 ]
}

_go_copy() { local q; if ! { t=$(mktemp -d -t go-copy.XXXXXX 2>/dev/null) && trap 'rm -rf "$t"' EXIT && mkdir -p "$t/$2/verdicts" && ln -s "${1%/*}/specs" "$t/$2/specs"; }; then printf 'cannot set up a private copy of the verdicts\n'; return 2; fi  # prim-ok: a sourced lib, and its callers do not load prim.sh
    while IFS= read -r q; do [ -z "$q" ] || cp -RL "$1/$q" "$t/$2/verdicts/" 2>/dev/null || { printf 'cannot copy the verdicts of %s\n' "$q"; return 2; }; done <<< "$3"; }
_go_same() { diff -r "$1" "$2" >/dev/null 2>&1 || { printf 'the verdicts of %s changed while they were read\n' "${1##*/}"; return 2; }; }
go_covering_go() (
    _go_scrub || return 2
    local LC_ALL=C v="$1/$2/verdicts" q z qids heads rc
    qids=$(go_pr_qids "$v" "$3" "$6") || { printf '%s\n' "$qids"; return 2; }
    local t live=$v; _go_copy "$v" "$2" "$qids" || return 2; set -- "$t" "${@:2}"; v="$1/$2/verdicts"
    local protected_word
    protected_word=$(go_protected_word "$4" "$7" "$6")
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        heads=$(sed -nE 's/^\*\*GO\*\* for head `([0-9a-f]{40})`\.?'$'\r''?$/\1/p' "$v/$q"/*.md 2>/dev/null | sort -u)
        while IFS= read -r z; do
            [ -n "$z" ] || continue
            [ "$z" != "$5" ] || continue
            git_clean -C "$4" merge-base --is-ancestor "$5" "$z" 2>/dev/null || continue
            [ "$z" = "$6" ] || git_clean -C "$4" merge-base --is-ancestor "$z" "$6" 2>/dev/null || continue
            go_trust_verdict "$1" "$q" "$z" "$7" "$3" "${9:-}" "$4" "$protected_word" >/dev/null || continue
            _go_no_scope "$v" "$q" "$z" || continue
            if [ "$8" = real ]; then
                rc=0; _go_real_go_at "$v/$q" "$z" "$2" "$3" || rc=$?
                [ "$rc" -ne 2 ] || return 2
                [ "$rc" -eq 0 ] || continue
            fi
            _go_same "$live/$q" "$v/$q"; return
        done <<< "$heads"
    done <<< "$qids"
    return 1
)

go_head_go() (
    _go_scrub || return 2
    local LC_ALL=C v="$1/$2/verdicts" q qids rc
    qids=$(go_pr_qids "$v" "$3" "$5") || { printf '%s\n' "$qids"; return 2; }
    local t live=$v; _go_copy "$v" "$2" "$qids" || return 2; set -- "$t" "${@:2}"; v="$1/$2/verdicts"
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        go_trust_verdict "$1" "$q" "$5" "$6" "$3" "${8:-}" "$4" >/dev/null || continue
        _go_no_scope "$v" "$q" "$5" || continue
        if [ "$7" = real ]; then
            rc=0; _go_real_go_at "$v/$q" "$5" "$2" "$3" || rc=$?
            [ "$rc" -ne 2 ] || return 2
            [ "$rc" -eq 0 ] || continue
        fi
        _go_same "$live/$q" "$v/$q"; return
    done <<< "$qids"
    return 1
)

go_judge_pending_holds() (
    _go_scrub || return 2
    local LC_ALL=C m h l x rc why out="" seen=" "
    why=$(go_judge_pending "$1/$2" "$3" "$5" "$7") || { printf '%s\n' "$why"; return 2; }
    for m in "$1/$2/judge-pending/$3".*; do
        [ -e "$m" ] || [ -L "$m" ] || continue
        h=${m##*/}; h=${h#"$3".}; h=${h%%.*}
        case "$seen" in *" $h "*) continue ;; esac
        seen="$seen$h "
        why=$(go_judge_pending "$1/$2" "$3" "$h" "$7") || { printf '%s\n' "$why"; return 2; }
        while IFS= read -r l; do
            [ -n "$l" ] || continue
            if [ "$h" = "$5" ]; then printf '%s %s\n' "$h" "$l"; return 1; fi
            out="$out$h $l"$'\n'
        done <<< "$why"
    done
    [ -n "$out" ] || return 0
    rc=0; why=$(go_head_go "$1" "$2" "$3" "$4" "$5" "$6" real) || rc=$?
    [ "$rc" -ne 0 ] || return 0
    [ "$rc" -eq 1 ] || { printf '%s\n' "$why"; return 2; }
    while IFS= read -r l; do
        [ -n "$l" ] || continue
        x=${l%% *}
        rc=0; why=$(go_covering_go "$1" "$2" "$3" "$4" "$x" "$5" "$6" real) || rc=$?
        case "$rc" in
            0) ;;
            1) printf '%s\n' "$l"; return 1 ;;
            *) printf '%s\n' "$why"; return 2 ;;
        esac
    done <<< "$out"
    return 0
)

go_earlier_nogo() (
    _go_scrub || return 2
    local LC_ALL=C v="$1/$2/verdicts" q qids recs l x rc frc why hl hrc=9
    qids=$(go_pr_qids "$v" "$3" "$5") || { printf '%s\n' "$qids"; return 2; }
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        recs=$(go_nogo_records "$v/$q" "$3") || { printf '%s\n' "$recs"; return 2; }
        while IFS= read -r l; do
            x=${l##* }
            [ -n "$x" ] && [ "$x" != "$5" ] || continue
            frc=0; hl=$(go_header_lines "${l% *}") && { grep -qxF -e "pr: $3" <<< "$hl" || frc=$?; } || frc=2
            case "$frc" in
                0) ;;
                1) continue ;;
                *) printf 'cannot read the verdict %s\n' "${l% *}"; return 2 ;;
            esac
            rc=0; git_clean -C "$4" merge-base --is-ancestor "$5" "$x" 2>/dev/null || rc=$?
            case "$rc" in
                0) printf 'verdict %s holds a NO-GO for head %s of PR %s, after the judged head %s\n' "$q" "${x:0:8}" "$3" "${5:0:8}"; return 1 ;;
                1) ;;
                *) printf 'cannot tell whether the NO-GO of %s for head %s comes after %s (git exit %s in %s)\n' "$q" "${x:0:8}" "${5:0:8}" "$rc" "$4"; return 2 ;;
            esac
            if [ "$hrc" -eq 9 ]; then
                hrc=0; why=$(go_head_go "$1" "$2" "$3" "$4" "$5" "$6" any "${7:-}") || hrc=$?
                [ "$hrc" -ne 2 ] || { printf '%s\n' "$why"; return 2; }
            fi
            [ "$hrc" -ne 0 ] || continue
            rc=0; why=$(go_covering_go "$1" "$2" "$3" "$4" "$x" "$5" "$6" any "${7:-}") || rc=$?
            case "$rc" in
                0) ;;
                1) printf 'verdict %s holds a NO-GO for the earlier head %s of PR %s, and no judge GO at a later head covers it\n' "$q" "${x:0:8}" "$3"; return 1 ;;
                *) printf '%s\n' "$why"; return 2 ;;
            esac
        done <<< "$recs"
    done <<< "$qids"
    return 0
)

_go_pr_records() {
    local LC_ALL=C q qids f out=""
    qids=$(go_pr_qids "$1" "$2" "$3") || { printf '%s\n' "$qids"; return 2; }
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        for f in "$1/$q"/*.md; do
            [ -e "$f" ] || continue
            go_verdict_snapshot "$f" || { printf 'cannot read the verdict %s\n' "$f"; return 2; }
            out="$out$f"$'\n'"$GO_VERDICT_SNAP"$'\n'
        done
    done <<< "$qids"
    printf '%s.' "$out"
}

go_nogo_pair() {
    local LC_ALL=C v="$1/$2/verdicts" was now why rc n=0
    was=$(_go_pr_records "$v" "$3" "$5") || { printf '%s\n' "$was"; return 2; }
    while [ "$n" -lt 3 ]; do
        rc=0
        why=$(go_earlier_nogo "$@") || rc=$?
        [ "$rc" -ne 0 ] || why=$(go_head_nogo "$v" "$3" "$4" "$5" "$2") || rc=$?
        [ "$rc" -eq 0 ] || { printf '%s\n' "$why"; return "$rc"; }
        now=$(_go_pr_records "$v" "$3" "$5") || { printf '%s\n' "$now"; return 2; }
        if [ "$now" = "$was" ]; then
            [ -z "$why" ] || printf '%s\n' "$why"
            return 0
        fi
        was=$now n=$((n + 1))
    done
    printf 'the verdicts of PR %s kept changing while they were read\n' "$3"
    return 2
}

go_verdict_route_id() {
    local header ids
    header=$(printf '%s' "$1" | go_header_lines /dev/stdin) || return 1
    ids=$(printf '%s\n' "$header" | sed -n '/^route_id:/p') || return 1
    case "$ids" in
        ''|'route_id: none') printf 'none\n' ;;
        *) [[ $ids =~ ^route_id:\ [0-9a-f]{12}$ ]] || return 1
           printf '%s\n' "${ids#route_id: }" ;;
    esac
}

go_legacy_native_claude_declared() {
    case "$1" in t3:*) return 1 ;; esac
    case "$(printf '%s' "$2" | LC_ALL=C tr '[:upper:]' '[:lower:]')" in claude-?*) ;; *) return 1 ;; esac
    [[ $'\n'$3 != *$'\n''provider:'* ]]
}

go_change_protected() (
    local LC_ALL=C dir="${1:-$2}" lib own pol="" names="" mb core own_slug dir_slug
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 0
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || exit 0
    own=$(cd "$lib/../.." && pwd -P) || exit 0
    own_slug=$(go_origin_slug "$own" --qualified) || exit 0
    dir_slug=$(go_origin_slug "$dir" --qualified) || exit 0
    [ -n "$own_slug" ] && [ "$own_slug" = "$dir_slug" ] || exit 0
    pol=$(go_trust_policy "$dir") || exit 0
    trap 'rm -f "$pol" "$names"' EXIT
    mb=$(git_clean -C "$dir" merge-base refs/remotes/origin/main "$3" 2>/dev/null) || exit 0
    names=$(mktemp -t go-change.XXXXXX) || exit 0
    git_clean -C "$dir" diff -z --name-only --no-renames "$mb" "$3" -- > "$names" 2>/dev/null || exit 0
    [ -s "$names" ] || exit 0
    core=$(git_clean -C "$dir" show refs/remotes/origin/main:scripts/ci/core-paths.txt 2>/dev/null) || exit 0
    core=$(grep -vE '^[[:space:]]*(#|$)' <<< "$core")
    [ -n "$core" ] || exit 0
    printf '%s\n' "$core" '^scripts/guardrails/' '(^|/)hooks/' >> "$pol" || exit 0
    grep -zqE -f "$pol" "$names"
    [ "$?" -ne 1 ] || exit 1
    exit 0
)

go_protected_word() {
    local rc=0
    if [ "${4:-}" != protected ]; then go_change_protected "$1" "$2" "$3" || rc=$?; [ "$rc" -eq 1 ] && return 0; fi
    printf protected
}

go_effort_counts() {
    case "$1" in
        high|xhigh) return 0 ;;
        medium) [ -z "$(go_protected_word "$2" "$3" "$4" "${5:-}")" ] ;;
        *) return 1 ;;
    esac
}

go_check_verdict_route() {
    local route header session vrepo origin bound vmodel vprovider veffort vbranch vpr delta_j delta_why delta_out protected=""
    local -a vargs
    header=$(printf '%s' "$1" | go_header_lines /dev/stdin) || return 2
    if grep -qE '^delta: no-op[[:space:]]*$' <<< "$1"; then
        printf 'a derivative verdict is not independent judge-route evidence.\n'
        return 2
    fi
    if [ "${5:-}" != cross-family ] && [[ $4 =~ ^lane-pr[1-9][0-9]*$ ]] && grep -qx 'lane-rubric: R1-R4' <<< "$header"; then
        return 0
    fi
    if ! route=$(go_verdict_route_id "$1"); then
        printf 'the signed verdict route id is malformed or ambiguous.\n'
        return 2
    fi
    session=$(printf '%s' "$1" | awk '/^## Verdict[[:space:]]*$/ { exit } /^writer-session: / { print substr($0, 17) }')
    if grep -q '^bound-from: ' <<< "$header"; then
        session=$(printf '%s\n' "$header" | sed -n 's/^route-session: //p')
    fi
    vmodel=$(printf '%s\n' "$header" | sed -n 's/^model: //p' | head -n 1)
    vprovider=$(printf '%s\n' "$header" | sed -n 's/^provider: //p' | head -n 1)
    veffort=$(printf '%s\n' "$header" | sed -n 's/^effort: //p' | head -n 1)
    vbranch=$(printf '%s\n' "$header" | sed -n 's/^branch: //p' | head -n 1)
    vpr=$(printf '%s\n' "$header" | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)
    case "$session" in
        t3:*)
            if [ -z "$vmodel" ] || [ -z "$vprovider" ] || [ -z "$veffort" ]; then
                printf 'judge route refused: a T3 verdict requires signed model, provider and effort fields.\n'
                return 2
            fi ;;
    esac
    if [ "$route" = none ]; then
        if [ "${5:-}" = cross-family ] || ! go_legacy_native_claude_declared "$session" "$vmodel" "$header"; then
            printf 'judge route refused: a T3 or non-Claude merge-trust verdict requires a valid route_id (got none).\n'
            return 2
        fi
        ! go_effort_counts "$veffort" "${6:-}" "$2" "$3" "${8:-}" || return 0
        printf 'judge route refused: review effort %s is below the effort this change requires.\n' "${veffort:-absent}"
        return 2
    fi
    vargs=("$route" "$3" "$session")
    [ -z "$vbranch" ] || vargs+=(--branch "$vbranch")
    [ -z "$vmodel" ] || vargs+=(--model "$vmodel")
    [ -z "$vprovider" ] || vargs+=(--provider "$vprovider")
    [ -z "$veffort" ] || vargs+=(--effort "$veffort")
    [ -z "$vpr" ] || vargs+=(--pr "$vpr")
    bound=$(sed -n 's/^bound-from: //p' <<< "$header")
    if [ "${7:-}" = branch-disposition ] && [ -z "$vpr" ]; then
        vargs+=(--branch-disposition true --base "${9:-}")
        [ -n "$bound" ] || bound=${8:-}
    fi
    [ -z "$bound" ] || vargs+=(--bound-from "$bound")
    vrepo=$(sed -n 's/^repo: //p' <<< "$header")
    origin=$(go_origin_slug "${6:-$2}" --qualified) || origin=""
    if [ -n "$origin" ] && { [ -z "$vrepo" ] || [ "${origin#*/}" = "$(printf '%s' "$vrepo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; }; then
        vargs+=(--repo "$origin")
    fi
    [ "${5:-}" != cross-family ] || vargs+=(--require-cross-family true)
    protected=$(go_protected_word "${6:-}" "$2" "$3" "${8:-}")
    [ -z "$protected" ] || vargs+=(--trust-change true)
    delta_why=""
    if [ -n "${6:-}" ] && [ "${7:-}" != full-floor ]; then
        if delta_j=$(go_delta_anchor_ok "$1" "$2" "$3" "$6" "${5:-}" "$protected"); then
            vargs+=(--delta-verified "$delta_j")
        else
            delta_why=$delta_j
        fi
    fi
    if ! delta_out=$(node "$2/scripts/lib/verify-judge-route.mjs" "${vargs[@]}" 2>&1); then
        [ -z "$delta_why" ] || printf 'finding anchor refused: %s\n' "$delta_why"
        printf '%s\n' "$delta_out"
        return 2
    fi
    [ -z "$delta_out" ] || printf '%s\n' "$delta_out"
}

go_trust_policy() (
    local LC_ALL=C lib own own_main co_main own_list main pol
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 1
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || { printf 'trust policy unreadable: cannot load the git scrub library\n'; return 1; }
    own=$(cd "$lib/../.." && pwd -P) || return 1
    if [ -z "${1:-}" ] || ! own_main=$(git_clean -C "$own" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' 2>/dev/null); then
        printf 'trust policy unreadable: no origin/main in the own checkout\n'
        return 1
    fi
    if ! co_main=$(git_clean -C "$1" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' 2>/dev/null) || [ "$co_main" != "$own_main" ]; then
        printf 'origin/main differs from the own checkout\n'
        return 1
    fi
    own_list=$(cat "$own/scripts/ci/ci-trust-paths.txt" 2>/dev/null) || own_list=""
    main=$(git_clean -C "$own" show "$own_main:scripts/ci/ci-trust-paths.txt" 2>/dev/null) || main=""
    own_list=$(grep -vE '^[[:space:]]*(#|$)' <<< "$own_list")
    main=$(grep -vE '^[[:space:]]*(#|$)' <<< "$main")
    if [ -z "$own_list" ] || [ -z "$main" ]; then
        printf 'trust policy unreadable: a trust list source is unreadable or empty\n'
        return 1
    fi
    pol=$(mktemp -t go-trust-policy.XXXXXX) || { printf 'trust policy unreadable: no temp file\n'; return 1; }
    printf '%s\n%s\n' "$own_list" "$main" | sort -u > "$pol" || { rm -f "$pol"; printf 'trust policy unreadable: cannot write the policy file\n'; return 1; }
    printf '%s\n' "$pol"
)

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_delta_anchor_ok() (
    local LC_ALL=C snap="$1" anchor="$2" ghead="$3" checkout="${4:-}" amode="${5:-}" inherited="${6:-}"
    local lib own route ask j q pr origin_own origin_co root scope qdir pol="" f rsnap rname rl rword rhead rhdr rpr rroute rwhy dc depth ok=0 deep=0
    local -a vfiles=()
    local sdir="" nsnap=0
    depth=${GO_DELTA_DEPTH:-0}
    case "$depth" in ''|*[!0-9]*) depth=8 ;; esac
    if [ "$depth" -ge 8 ]; then
        printf 'anchor recursion past 8\n'
        return 1
    fi
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 1
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || { printf 'cannot load the git scrub library\n'; return 1; }
    own=$(cd "$lib/../.." && pwd -P) || return 1
    origin_own=$(git_clean -C "$own" remote get-url origin 2>/dev/null | sed -E 's#^(https?://[^/]+/|git@[^:]+:)##; s#\.git/?$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')
    origin_co=$(git_clean -C "$checkout" remote get-url origin 2>/dev/null | sed -E 's#^(https?://[^/]+/|git@[^:]+:)##; s#\.git/?$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')
    if [ -z "$checkout" ] || [ -z "$origin_own" ] || [ "$origin_own" != "$origin_co" ]; then
        printf 'the checkout has another origin than the own checkout\n'
        return 1
    fi
    if ! route=$(go_verdict_route_id "$snap") || [ "$route" = none ]; then
        printf 'the verdict carries no route id to anchor\n'
        return 1
    fi
    if ! ask=$(node "$anchor/scripts/lib/verify-judge-route.mjs" --delta-ask "$route" "$ghead" 2>&1); then
        printf '%s\n' "$ask"
        return 1
    fi
    j=${ask%% *}; q=${ask#* }
    case "$q" in go-pr-*|lane-pr*|dsk[0-9]*) printf 'no qualifying anchor record: reserved qid %s\n' "$q"; return 1 ;; esac
    pol=$(go_trust_policy "$checkout") || { printf '%s\n' "$pol"; return 1; }
    trap 'rm -rf "$pol" "$sdir"' EXIT
    mkdir -m 700 "$pol.d" || { printf 'cannot create a private snapshot directory\n'; return 1; }
    sdir="$pol.d"
    if ! git_clean -C "$checkout" cat-file -e "$j^{commit}" 2>/dev/null || ! git_clean -C "$checkout" cat-file -e "$ghead^{commit}" 2>/dev/null \
        || ! git_clean -C "$checkout" merge-base --is-ancestor "$j" "$ghead" 2>/dev/null; then
        printf 'the anchor %s is not an ancestor of %s\n' "${j:0:8}" "${ghead:0:8}"
        return 1
    fi
    pr=$(printf '%s' "$snap" | go_header_lines /dev/stdin | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)
    if ! declare -F go_resolve_root >/dev/null 2>&1 || ! root=$(go_resolve_root "$anchor") || ! scope=$(go_verdict_scope "$anchor" ""); then
        printf 'no qualifying anchor record: the verdict scope cannot be resolved\n'
        return 1
    fi
    qdir="$root/$scope/verdicts/$q"
    for f in "$qdir"/*.md; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        go_verdict_snapshot "$f" || continue
        rsnap=$GO_VERDICT_SNAP
        rname=${f##*/}; rname=${rname%.md}
        rl=$(printf '%s' "$rsnap" | go_verdict_line /dev/stdin) || continue
        rword=$(printf '%s\n' "$rl" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `[0-9a-f]{40}`\.?$/\1/p')
        rhead=$(printf '%s\n' "$rl" | sed -nE 's/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/\2/p')
        [ -n "$rword" ] && [ "$rhead" = "$j" ] || continue
        go_verdict_mac_ok_text "$rsnap" "$scope" "$q" "$rname" || continue
        grep -qE '^(delta: no-op|delta-(scope|from): |bound-from: )' <<< "${rsnap//$'\r'/}" && continue
        rhdr=$(printf '%s' "$rsnap" | go_header_lines /dev/stdin) || continue
        rpr=$(printf '%s\n' "$rhdr" | sed -nE 's/^pr: ([1-9][0-9]*)$/\1/p' | head -n 1)
        [ -n "$pr" ] && [ "$rpr" = "$pr" ] || continue
        rroute=$(go_verdict_route_id "$rsnap") && [ "$rroute" != none ] || continue
        if ! rwhy=$(GO_DELTA_DEPTH=$((depth + 1)) go_check_verdict_route "$rsnap" "$anchor" "$j" "$q" "$amode" "$checkout" "" "$inherited" 2>&1); then
            case "$rwhy" in *'anchor recursion past 8'*) deep=1 ;; esac
            continue
        fi
        nsnap=$((nsnap + 1))
        printf '%s' "$rsnap" > "$sdir/$nsnap.md" || { printf 'cannot copy a verified anchor snapshot\n'; return 1; }
        vfiles+=(--verdict-file "$sdir/$nsnap.md")
        ok=1
    done
    if [ "$ok" -ne 1 ]; then
        [ "$deep" -ne 1 ] || printf 'anchor recursion past 8\n'
        printf 'no qualifying anchor record under %s for the anchor %s%s\n' "verdicts/$q" "${j:0:8}" "${amode:+ (anchor not verified $amode)}"
        [ -z "$amode" ] || printf 'anchor not verified %s\n' "$amode"
        return 1
    fi
    dc=$(cd "$checkout" && bash "$lib/../handover/chief-kit/delta-class.sh" "${vfiles[@]}" --trust-file "$pol" "$j" "$ghead" 2>/dev/null) || dc=trust
    case "$dc" in
        finding|none) printf '%s\n' "$j" ;;
        *) printf 'delta classifies %s, so the deep floor stays\n' "${dc:-trust}"; return 1 ;;
    esac
)

go_record_sha256() {
    _go_sha256
}

go_supersede_entry_ok() {
    local LC_ALL=C p
    [ "$#" -eq 3 ] || return 1
    for p in "$1" "$2"; do
        case "$p" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac
    done
    case "$3" in *[!0123456789abcdef]*) return 1 ;; esac
    [ "${#3}" -eq 64 ]
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_nogo_records() {
    local LC_ALL=C files frc nf l nh out="" cr=$'\r' gore='^\*\*GO\*\* for head `[0-9a-f]{40}`\.?$'
    [ -e "$1" ] || return 0
    if [ ! -d "$1" ] || [ ! -r "$1" ] || [ ! -x "$1" ]; then
        printf 'cannot read the verdict directory %s, so a NO-GO there cannot be ruled out\n' "$1"
        return 2
    fi
    for nf in "$1"/*.md; do [ -e "$nf" ] && break; done
    [ -e "$nf" ] || return 0
    frc=0; files=$(grep -lxE -e "pr: ${2}${cr}?" "$1"/*.md 2>/dev/null) || frc=$?
    if [ "$frc" -gt 1 ]; then
        printf 'cannot read the verdicts of %s (grep exit %s), so a NO-GO there cannot be ruled out\n' "${1##*/}" "$frc"
        return 2
    fi
    while IFS= read -r nf; do
        [ -n "$nf" ] || continue
        if ! l=$(go_verdict_line "$nf"); then
            printf 'cannot read the verdict %s, so a NO-GO in it cannot be ruled out\n' "$nf"
            return 2
        fi
        nh=$(printf '%s\n' "$l" | sed -nE 's/^\*\*NO-GO\*\* for head `([0-9a-f]{40})`\.?$/\1/p')
        if [ -z "$nh" ]; then
            [[ $l =~ $gore ]] && continue
            printf 'the verdict %s names PR %s but its verdict line is neither a GO nor a NO-GO for a full head, so a NO-GO in it cannot be ruled out\n' "$nf" "$2"
            return 2
        fi
        out="$out$nf $nh"$'\n'
    done <<< "$files"
    [ -z "$out" ] || printf '%s' "$out"
}

go_nogo_cause() {
    local snap c=""
    if go_verdict_snapshot /dev/stdin; then
        snap=$GO_VERDICT_SNAP
        if go_verdict_mac_ok_text "$snap" "$1" "$2" "$3"; then
            c=$(printf '%s' "$snap" | go_header_lines /dev/stdin | sed -n 's/^nogo-cause: //p')
        fi
    fi
    case "$c" in
        ci|outside-code|authority|thin-question) printf '%s\n' "$c" ;;
        *) printf 'defect\n' ;;
    esac
}

go_pr_ticket() {
    local t
    case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac
    t=$(cd "${2:-.}" 2>/dev/null && "${GH:-gh}" pr view "$1" ${3:+--repo "$3"} --json title --jq .title 2>/dev/null </dev/null) || return 1
    [[ $t =~ \[([A-Z][A-Z0-9]*-[0-9]+)\] ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

go_ruling_held() {
    local LC_ALL=C row m mrow tk key
    case "$2" in ''|0*|*[!0-9]*) return 1 ;; esac
    [ -f "$1" ] && [ -r "$1" ] || return 1
    row=$(grep -F -e "{\"id\": $2," "$1" 2>/dev/null | grep -E -e "^\{\"id\": $2," | tail -n 1) || return 1
    [ -n "$row" ] || return 1
    case "$row" in *'"reserved": true'*) return 1 ;; esac
    case "$row" in *', "status": "in-force", '*) ;; *) return 1 ;; esac
    while IFS= read -r m; do
        [ -n "$m" ] || continue
        mrow=$(grep -F -e "{\"id\": $m," "$1" 2>/dev/null | grep -E -e "^\{\"id\": $m," | tail -n 1)
        case "$mrow" in *', "status": "in-force", '*) return 1 ;; esac
    done <<< "$(grep -E -e "\"replaces\": \[([0-9]+, )*$2(, [0-9]+)*\]" "$1" 2>/dev/null | sed -n 's/^{"id": \([0-9][0-9]*\),.*/\1/p' | sort -u)"
    tk=${row#*'"tickets": ['}
    [ "$tk" != "$row" ] || return 1
    tk=${tk%%]*}
    key=$(go_pr_ticket "${3:-}" "${4:-}" "${5:-}") || return 1
    case ", $tk, " in *", \"$key\", "*) return 0 ;; esac
    return 1
}

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
_go_newest_real_go() {
    local LC_ALL=C rf rl snap name t hl newest="" nfile="" nsnap="" tie=single qid=${1##*/}
    GO_NRG_OUT="" GO_NRG_SNAP=""
    for rf in "$1"/*.md; do
        [ -f "$rf" ] || continue
        if ! go_verdict_snapshot "$rf"; then
            GO_NRG_OUT="cannot read the verdict $rf"
            return 2
        fi
        snap=$GO_VERDICT_SNAP
        rl=$(printf '%s' "$snap" | go_verdict_line /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
        case "$rl" in '**GO** for head `'"$2"'`'|'**GO** for head `'"$2"'`.') ;; *) continue ;; esac
        if grep -qE '^(delta: no-op|bound-from: )' <<< "${snap//$'\r'/}"; then continue; fi
        if [ -n "${4:-}" ]; then
            hl=$(printf '%s' "${snap//$'\r'/}" | go_header_lines /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
            grep -qxF -e "pr: $4" <<< "$hl" || continue
        fi
        name=${rf##*/}; name=${name%.md}
        go_verdict_mac_ok_text "$snap" "$3" "$qid" "$name" || continue
        t=$(printf '%s' "$snap" | go_written_at /dev/stdin) || { GO_NRG_OUT="cannot read the verdict $rf"; return 2; }
        [ -n "$t" ] || continue
        if [ -z "$newest" ] || [[ $t > $newest ]]; then
            newest=$t nfile=$rf nsnap=$snap tie=single
        elif [ "$t" = "$newest" ]; then
            tie=tie
        fi
    done
    if [ -n "$newest" ]; then
        GO_NRG_OUT="$newest $nfile $tie" GO_NRG_SNAP=$nsnap
    fi
    return 0
}

go_newest_real_go() {
    local rc=0
    _go_newest_real_go "$1" "$2" "$3" || rc=$?
    [ -z "$GO_NRG_OUT" ] || printf '%s\n' "$GO_NRG_OUT"
    return "$rc"
}

go_supersede_from_snap() {
    local LC_ALL=C snap="$1" f="${2:-<verdict>}" t hl l e q rest n s out=""
    if grep -qE '^(delta: no-op|bound-from: )' <<< "${snap//$'\r'/}"; then
        return 0
    fi
    t=$(printf '%s' "$snap" | go_written_at /dev/stdin) || { printf 'cannot read the stamp of the verdict %s\n' "$f"; return 2; }
    [ -n "$t" ] || return 0
    hl=$(printf '%s' "$snap" | go_header_lines /dev/stdin) || { printf 'cannot read the header of the verdict %s\n' "$f"; return 2; }
    while IFS= read -r l; do
        case "$l" in supersedes:*) ;; *) continue ;; esac
        e=${l#supersedes: }
        q=${e%%/*}; rest=${e#*/}; n=${rest%%:*}; s=${rest#*:}
        if [ "$l" != "supersedes: $q/$n:$s" ] || ! go_supersede_entry_ok "$q" "$n" "$s"; then
            printf 'the GO %s carries a malformed supersedes: line (%s); it must be exactly supersedes: <qid>/<name>:<sha256>\n' "$f" "$l"
            return 2
        fi
        out="$out$q $n $s"$'\n'
    done <<< "$hl"
    [ -z "$out" ] || while IFS= read -r l; do
        case "$l" in ruling:*) ;; *) continue ;; esac
        if [[ ! $l =~ ^ruling:\ [1-9][0-9]*$ ]]; then
            printf 'the GO %s carries a malformed ruling: line (%s); it must be exactly ruling: <decision id>\n' "$f" "$l"
            return 2
        fi
        out="${out}ruling ${l#ruling: }"$'\n'
    done <<< "$hl"
    [ -z "$out" ] || printf '%s\n%s' "$t" "$out"
}

go_supersede_of() {
    local LC_ALL=C rc=0 f
    _go_newest_real_go "$1" "$2" "$3" "${4:-}" || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$GO_NRG_OUT"
        return 2
    fi
    [ -n "$GO_NRG_OUT" ] || return 0
    [ "${GO_NRG_OUT##* }" = single ] || return 0
    f=${GO_NRG_OUT#* }; f=${f% *}
    go_supersede_from_snap "$GO_NRG_SNAP" "$f"
}

# go_nogo_after <verdicts-dir> <pr> <anchor> <head> [<supersede-set> <scope>] — rc 1 on a
# NO-GO for <pr> at <head> or a descendant (go_nogo_records), rc 2 on a read failure. A NO-GO at
# <head> is skipped only when go_supersede_of's <supersede-set> names it, one snapshot of it
# hashes to that sha, its cause is ci, outside-code, authority or thin-question and its stamp is
# strictly older than the set's line 1; each skip prints `superseded <qid> <name> <head> <go-written-at>`.
go_nogo_after() {
    local LC_ALL=C qids q recs rl nf nh name want ksnap ksha kc kt kr st="" sup="" grc
    qids=$(go_pr_qids "$1" "$2" "$4") || { printf '%s\n' "$qids"; return 2; }
    if [ -n "${5:-}" ] && [ -n "${6:-}" ]; then
        st=${5%%$'\n'*}
        [[ $st =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || st=""
    fi
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        recs=$(go_nogo_records "$1/$q" "$2") || { printf '%s\n' "$recs"; return 2; }
        while IFS= read -r rl; do
            [ -n "$rl" ] || continue
            nf=${rl% *}; nh=${rl##* }
            if [ "$nh" = "$4" ] && [ -n "$st" ]; then
                name=${nf##*/}; name=${name%.md}
                want=$(printf '%s\n' "$5" | awk -v q="$q" -v n="$name" 'NR > 1 && NF == 3 && $1 == q && $2 == n { print $3; exit }')
                if [ -n "$want" ]; then
                    if ! go_verdict_snapshot "$nf"; then
                        printf 'cannot read the verdict %s whole, so whether the GO supersedes it cannot be told\n' "$nf"
                        return 2
                    fi
                    ksnap=$GO_VERDICT_SNAP
                    ksha=$(printf '%s' "$ksnap" | go_record_sha256) || { printf 'cannot hash the verdict %s, so whether the GO supersedes it cannot be told\n' "$nf"; return 2; }
                    if [ "$ksha" = "$want" ]; then
                        kc=$(printf '%s' "$ksnap" | go_nogo_cause "$6" "$q" "$name")
                        kt=$(printf '%s' "$ksnap" | go_written_at /dev/stdin) || { printf 'cannot read the stamp of the verdict %s\n' "$nf"; return 2; }
                        if [ "$kc" = authority ]; then
                            kc=defect
                            while IFS= read -r kr; do
                                [ -n "$kr" ] || continue
                                if go_ruling_held "${1%/*}/specs/decisions/rulings-in-force.jsonl" "$kr" "$2" "$3"; then kc=authority; break; fi
                            done <<< "$(printf '%s\n' "$5" | awk 'NR > 1 && NF == 2 && $1 == "ruling" { print $2 }')"
                        fi
                        case "$kc" in
                            ci|outside-code|authority|thin-question)
                                if [ -n "$kt" ] && [[ $st > $kt ]]; then
                                    sup="${sup}superseded $q $name $nh $st"$'\n'
                                    continue
                                fi ;;
                        esac
                    fi
                fi
            fi
            grc=0
            if [ "$nh" != "$4" ]; then
                (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
                 git -C "$3" merge-base --is-ancestor "$4" "$nh" 2>/dev/null) || grc=$?
            fi
            case "$grc" in
                0) printf 'verdict %s holds a NO-GO for head %s of PR %s, at or after the judged head %s: a GO does not carry past it\n' "$q" "${nh:0:8}" "$2" "${4:0:8}"
                   return 1 ;;
                1) ;;
                *) printf 'cannot tell whether the NO-GO of %s for head %s comes after %s (git exit %s in %s)\n' "$q" "${nh:0:8}" "${4:0:8}" "$grc" "$3"
                   return 2 ;;
            esac
        done <<< "$recs"
    done <<< "$qids"
    [ -z "$sup" ] || printf '%s' "$sup"
}

go_clean_main_merge() (
    local lib m
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 1
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || return 1
    git_env_scrub
    if ! cd "$1" || ! m=$(bash "$lib/../cr/review-round.sh" clean-merge-forward "$2" "$3" 2>/dev/null) || [ -z "$m" ]; then
        printf '%s..%s is not a clean merge of main (or origin/main here is older than that merge: git fetch origin), so a judge must rule on %s itself\n' "${2:0:8}" "${3:0:8}" "${3:0:8}"
        return 1
    fi
    printf '%s\n' "$m"
)

# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
go_noop_carry() (
    local chain line why rc root="" rf rl drc real=0 cr=$'\r' cscope sset sup="" judged name hdr carry_repo expected lib origin dc mains=" " cm
    local -a root_files=()
    lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || return 2
    # shellcheck source=scripts/lib/git-clean.sh
    . "$(dirname "${BASH_SOURCE[0]}")/git-clean.sh" || return 2
    if [ -z "$4" ] || ! git_clean -C "$4" rev-parse --show-toplevel >/dev/null 2>&1 || ! git_clean -C "$4" cat-file -e "$5^{commit}" 2>/dev/null; then
        printf 'the derivative carry has no authoritative checkout for this head\n'
        return 2
    fi
    if [ -n "${8:-}" ]; then
        origin=$(git_clean -C "$4" remote get-url origin 2>/dev/null) || return 2
        carry_repo=$(printf '%s' "$origin" | sed -E 's#^(https?://[^/]+/|git@[^:]+:)##; s#\.git/?$##' | LC_ALL=C tr '[:upper:]' '[:lower:]')
        expected=$(printf '%s' "$8" | LC_ALL=C tr '[:upper:]' '[:lower:]')
        if [ "$carry_repo" != "$expected" ]; then
            printf 'the derivative carry checkout does not match the repo scope\n'
            return 2
        fi
    fi
    chain=$(go_noop_chain "$1" "$2" "$5") || { printf '%s\n' "$chain"; return 2; }
    cscope=$(go_verdict_scope "$7" "${8:-}") || return 2
    local inherited
    inherited=$(go_protected_word "$4" "$7" "$5" "${10:-}")
    [ "$1" = "$6/$cscope/verdicts" ] || { printf 'the derivative carry verdict scope does not match\n'; return 2; }
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        root=${line%% *}
        judged=${line#* }
        if [ "$judged" != - ]; then
            name="delta-noop-$root"
            if ! go_verdict_snapshot "$1/$2/$name.md" || ! go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$cscope" "$2" "$name"; then
                printf 'the derivative hop %s has no valid mac\n' "$root"
                return 2
            fi
            hdr=$(printf '%s' "$GO_VERDICT_SNAP" | go_header_lines /dev/stdin) || return 2
            rl=$(printf '%s' "$GO_VERDICT_SNAP" | go_verdict_line /dev/stdin) || return 2
            case "$rl" in '**GO** for head `'"$root"'`'|'**GO** for head `'"$root"'`.') ;; *) printf 'the derivative hop has a mismatched head\n'; return 2 ;; esac
            if [ "$(sed -n '/^pr:/p' <<< "$hdr")" != "pr: $3" ] || [ "$(sed -n '/^repo:/p' <<< "$hdr")" != "${8:+repo: $8}" ] \
                || [ "$(sed -n '/^delta:/p' <<< "$hdr")" != 'delta: no-op' ] || [ "$(sed -n '/^delta-judged:/p' <<< "$hdr")" != "delta-judged: $judged" ] \
                || [ "$(sed -n '/^delta-class:/p' <<< "$hdr")" != 'delta-class: none' ]; then
                printf 'the derivative hop %s has mismatched scope or delta evidence\n' "$root"
                return 2
            fi
            cm=$(sed -nE 's/^delta-main: ([0-9a-f]{40})$/\1/p' <<< "$hdr")
            if [ "${#cm}" -ne 40 ]; then
                printf 'the carry record %s names no main commit: it was written before a carry had to be a clean merge of main, so a judge must rule on %s itself\n' "$name" "${root:0:8}"
                return 1
            fi
            mains="$mains$root=$cm "
        fi
        sset=""
        if [ -n "$cscope" ]; then
            sset=$(go_supersede_of "$1/$2" "$root" "$cscope" "$3") || { printf '%s\n' "$sset"; return 2; }
        fi
        rc=0; why=$(go_nogo_after "$1" "$3" "$4" "$root" "$sset" "$cscope") || rc=$?
        [ "$rc" -eq 0 ] || { printf '%s\n' "$why"; return "$rc"; }
        [ -z "$why" ] || sup="$sup$why"$'\n'
    done <<< "$chain"
    for rf in "$1/$2"/*.md; do
        [ -e "$rf" ] || continue
        if ! rl=$(go_verdict_line "$rf"); then
            printf 'cannot read the verdict %s\n' "$rf"
            return 2
        fi
        case "$rl" in '**GO** for head `'"$root"'`'|'**GO** for head `'"$root"'`.') ;; *) continue ;; esac
        drc=0; grep -qxE "delta: no-op${cr}?" "$rf" 2>/dev/null || drc=$?
        case "$drc" in
            0) ;;
            1) real=1; root_files+=(--verdict-file "$rf") ;;
            *) printf 'cannot read the verdict %s\n' "$rf"; return 2 ;;
        esac
    done
    if [ "$real" -ne 1 ]; then
        printf 'the GO of %s at %s rests on %s, where %s holds no real (judged, not no-op) GO\n' "$2" "${5:0:8}" "${root:0:8}" "$2"
        return 1
    fi
    if ! go_trust_verdict "$6" "$2" "$root" "$7" "$3" "${8:-}" "$4" "$inherited" >/dev/null; then
        printf 'the GO of %s at %s rests on %s, where the verdicts of %s do not hold a valid GO\n' "$2" "${5:0:8}" "${root:0:8}" "$2"
        return 1
    fi
    while IFS=' ' read -r rf judged; do
        [ -n "$rf" ] && [ "$judged" != - ] || continue
        if ! git_clean -C "$4" merge-base --is-ancestor "$judged" "$rf" 2>/dev/null; then
            printf 'the derivative hop %s is not descended from its judged head\n' "$rf"
            return 1
        fi
        dc=$(cd "$4" && bash "$lib/../handover/chief-kit/delta-class.sh" "${root_files[@]}" ${9:+--trust-file "$9"} "$root" "$rf" 2>/dev/null) || dc=trust
        if [ "$dc" != none ]; then
            printf 'the derivative delta from %s to %s classifies %s, not none\n' "$root" "$rf" "$dc"
            return 1
        fi
        cm=$(go_clean_main_merge "$4" "$root" "$rf") || { printf '%s\n' "$cm"; return 1; }
        case "$mains" in
            *" $rf=$cm "*) ;;
            *) printf 'the carry record at %s names another main commit than the merge holds (%s)\n' "${rf:0:8}" "${cm:0:8}"; return 1 ;;
        esac
        if [ -n "${11:-}" ] && ! { [[ "${11}" =~ ^[0-9a-f]{40}$ ]] && git_clean -C "$4" merge-base --is-ancestor "$cm" "${11}" 2>/dev/null; }; then
            printf 'the main commit %s is not in the base GitHub names for this pull request (or that base could not be read, or git fetch origin is owed), so a judge must rule on %s itself\n' "${cm:0:8}" "${rf:0:8}"
            return 1
        fi
    done <<< "$chain"
    [ -z "$sup" ] || printf '%s' "$sup"
)

go_merge_only() (
    _go_scrub >/dev/null || return 1
    export GIT_NO_REPLACE_OBJECTS=1
    local at="$3" line gm_tree main base ours theirs f
    local -a p names=(--name-only --no-renames --no-relative --ignore-submodules=none)
    [ "$2" != "$3" ] || return 1
    main=$'\n'$(git -C "$1" rev-list --first-parent refs/remotes/origin/main 2>/dev/null)$'\n' || return 1
    while [ "$at" != "$2" ]; do
        line=$(git -C "$1" rev-list --parents -n 1 "$at" 2>/dev/null) || return 1
        read -r -a p <<< "$line"
        [ "${#p[@]}" -eq 3 ] || return 1
        [[ $main == *$'\n'"${p[2]}"$'\n'* ]] || return 1
        gm_tree=$(git -C "$1" merge-tree --write-tree "${p[1]}" "${p[2]}" 2>/dev/null) || return 1
        [ "$gm_tree" = "$(git -C "$1" rev-parse "$at^{tree}" 2>/dev/null)" ] || return 1
        base=$(git -C "$1" merge-base "${p[1]}" "${p[2]}" 2>/dev/null) || return 1
        ours=$(git -C "$1" diff "${names[@]}" "$base" "${p[1]}" 2>/dev/null) || return 1
        theirs=$(git -C "$1" log --first-parent --diff-merges=first-parent "${names[@]}" --format= "$base..${p[2]}" 2>/dev/null) || return 1
        while IFS= read -r f; do
            [ -z "$f" ] || [[ $'\n'"$theirs"$'\n' != *$'\n'"$f"$'\n'* ]] || return 1
        done <<< "$ours"
        at=${p[1]}
    done
)

go_carry_gate() {
    go_trust_verdict "$1" "$3" "$5" "$7" "$4" "${8:-}" "$6" "" "${9:-unread}" || return 1
}

go_stop_file() {
    local dir="${HOME:-}" n part
    [ -n "$dir" ] || { printf 'HOME is unset\n'; return 0; }
    for part in .himmel state cp ''; do
        [ -x "$dir" ] || { printf '%s cannot be searched\n' "$dir"; return 0; }
        [ -n "$part" ] || break
        dir="$dir/$part"
        [ -e "$dir" ] || [ -L "$dir" ] || return 1
    done
    for n in "$@"; do
        if [ -e "$dir/off.$n" ] || [ -L "$dir/off.$n" ]; then
            printf '%s\n' "$dir/off.$n"
            return 0
        fi
    done
    return 1
}

go_pr_hold() {
    _go_pr_hold "$1" "$2" "$3" "${4-}"
}

_go_pr_hold() (
    keyless=0
    [ "${1:-}" != --keyless-ok ] || { keyless=1; shift; }
    nwo=$1 pr=$2 anchor=$3 doc=${4-}
    held() { printf '%s\n' "$1"; exit 0; }
    title=$("${GH:-gh}" pr view "$pr" -R "$nwo" --json title --jq .title 2>/dev/null) || held "cannot read PR $pr's title from GitHub"
    keys=$(printf '%s' "$title" | grep -oE '[A-Z][A-Z0-9]*-[0-9]+' | sort -u)
    [ -n "$keys" ] || [ "$keyless" -eq 1 ] || held "PR $pr's title carries no ticket key, so its labels cannot be read"
    for key in $keys; do
        if [ -n "${JIRA_CMD:-}" ]; then
            jira=("$JIRA_CMD")
        else
            common=$(git -C "$anchor" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
                || held "cannot read $key from Jira"
            jira=(env JIRA_PROJECT_KEY="${JIRA_PROJECT_KEY:-HIMMEL}" node "$(dirname "$common")/scripts/jira/dist/index.js")
        fi
        if ! out=$("${jira[@]}" get "$key" --json 2>/dev/null); then held "cannot read $key from Jira"; fi
        if ! labels=$(printf '%s\n' "$out" | jq -nr --arg k "$key" 'input | if .key == $k and (.fields.labels | type == "array" and all(type == "string")) then .fields.labels[] else error("data") end' 2>/dev/null); then
            held "Jira's answer for $key is not the ticket's data"
        fi
        for label in $labels; do
            case "$label" in
                held|operator-gated|operator-decision|operator|operator-present) held "$key carries the label $label" ;;
            esac
        done
    done
    [ "$#" -ge 4 ] || exit 1
    [ -f "$doc" ] || held "the chief doc $doc is not a regular file"
    [ -r "$doc" ] || held "cannot read the chief doc $doc"
    holds=$(awk '$0 == "## Live state" { s = 1; next } s && /^## / { s = 0 }
                 s && /^[[:space:]]*([-*+][[:space:]]+)?merge-hold:/ { sub(/^[^:]*:[[:space:]]*/, ""); print }' "$doc") \
        || held "cannot read the chief doc $doc"
    for tok in $(printf '%s\n' "$holds" | tr -d '`' | tr ',;' '  '); do
        tok="${tok#\#}"
        [ "$tok" = all ] && held "the chief doc's Live state holds all merges (merge-hold: all)"
        [ "$tok" = "$pr" ] && held "the chief doc's Live state holds PR $pr (merge-hold:)"
        for key in $keys; do
            [ "$tok" = "$key" ] && held "the chief doc's Live state holds $key (merge-hold:)"
        done
    done
    exit 1
)

pr_files() (
    nwo=$1 pr=$2 sha=$3 gh_bin=${GH:-gh}
    refuse() { printf 'files %s\n' "$1"; exit 2; }
    pr_jq='"\(.head.sha)|\(.changed_files)"'
    meta=$("$gh_bin" api "repos/$nwo/pulls/$pr" --jq "$pr_jq" 2>/dev/null) \
        || refuse "cannot read PR #$pr's head and changed-file count"
    [ "${meta%%|*}" = "$sha" ] || refuse "PR #$pr's head is ${meta%%|*}, not the certified $sha"
    count=${meta#*|}
    case "$count" in ''|*[!0-9]*) refuse "PR #$pr's changed-file count is unreadable" ;; esac
    files=$("$gh_bin" api "repos/$nwo/pulls/$pr/files" --paginate \
        --jq '.[] | [.filename, (.previous_filename // "")] | @tsv' 2>/dev/null) \
        || refuse "cannot list PR #$pr's changed files"
    listed=0; rows=0
    if [ -n "$files" ]; then
        rows=$(printf '%s\n' "$files" | wc -l | tr -d ' ')
        listed=$(printf '%s\n' "$files" | cut -f1 | LC_ALL=C sort -u | wc -l | tr -d ' ')
    fi
    [ "$rows" -lt 3000 ] \
        || refuse "PR #$pr's files listing reached its 3000-row cap, so it may be truncated"
    [ "$listed" -eq "$count" ] \
        || refuse "listed $listed of PR #$pr's $count changed files (the listing stops at 3000)"
    meta=$("$gh_bin" api "repos/$nwo/pulls/$pr" --jq "$pr_jq" 2>/dev/null) || meta=""
    [ "${meta%%|*}" = "$sha" ] || refuse "PR #$pr's head moved while its files were listed"
    printf '%s\n' "$files"
)

MERGE_CLASSES="tests"
# shellcheck disable=SC2034
MERGE_CLASSES+=" code"

pr_class() (
    LC_ALL=C
    rc=0
    out=$(trust_path_check "$1" "$2" "$3" "$4" "$5") || rc=$?
    case "$rc:${out%% *}" in
        0:none|0:hit|0:not-adopted|2:anchor) ;;
        *) exit 1 ;;
    esac
    [ "$rc:${out%% *}" = 0:none ] || { printf 'trust\n'; exit 0; }
    files=$(pr_files "$1" "$2" "$3") || exit 1
    paths=$(printf '%s\n' "$files" | tr '\t' '\n' | grep -v '^$')
    class=code
    if [ -n "$paths" ] && ! grep -q '^docs/' <<< "$paths" \
        && ! grep -qvE '^scripts/evidence/drivers/|(^|/)(test|tests|fixtures)/|(^|/)test[-_][^/]*$|\.test\.[^./]+$' <<< "$paths"; then
        class=tests
    fi
    printf '%s\n' "$class"
)

trust_path_check() (
    tp_nwo=$1 tp_pr=$2 tp_sha=$3 tp_branch=$4 anchor=$5 gh_bin=${GH:-gh}
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
    refuse() { printf '%s %s\n' "$1" "$2"; exit 2; }
    other_repo() {
        local url
        case "$tp_nwo" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
        url=$(git -C "$anchor" config --get remote.origin.url 2>/dev/null) || return 1
        url=${url%/}; url=${url%.git}
        case "$url" in
            https://github.com/*) url=${url#https://github.com/} ;;
            ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
            git@github.com:*) url=${url#git@github.com:} ;;
            *) return 1 ;;
        esac
        case "$url" in ''|*/*/*|*[!A-Za-z0-9._/-]*) return 1 ;; */*) ;; *) return 1 ;; esac
        [ "$(printf '%s' "$url" | LC_ALL=C tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$tp_nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]
    }
    core="$anchor/scripts/ci/ci-trust-paths-core.txt"
    settings_adopted() {
        local v names pat='scripts/hooks/[A-Za-z0-9._-]+[.]sh'
        names=$(bash "$anchor/scripts/lib/wire-pretooluse-hooks.sh" --print-hook-set 2>/dev/null \
            | jq -r '[.[] | .name, .aliases[]] | join("|")' 2>/dev/null) || names=
        [ -n "$names" ] && pat="scripts/hooks/($names)[.]sh"
        v=$(printf '%s' "$1" | jq -r --arg pat "$pat" '
            if (.env.HIMMEL_REPO // "") != "" then "yes"
            elif [(.hooks.PreToolUse? // empty) | .. | .command? | strings] | any(test($pat)) then "yes"
            else "no" end' 2>/dev/null) || v=
        case "$v" in
            yes) return 0 ;;
            no) return 1 ;;
            *) refuse list "cannot parse .claude/settings.json on $tp_branch" ;;
        esac
    }
    adopted() {
        local s r=0 allow="$anchor/scripts/guardrails/himmel-adopted.json"
        if [ -e "$allow" ]; then
            jq -e 'type == "array"' "$allow" >/dev/null 2>&1 || refuse list "cannot parse scripts/guardrails/himmel-adopted.json in $anchor"
            jq -e --arg n "$tp_nwo" \
                'any(.[]; ((.nwo? // "") | ascii_downcase) == ($n | ascii_downcase))' "$allow" >/dev/null 2>&1 && return 0
        fi
        case "$tp_pr" in
            br-*)
                lg_git cat-file -e "$lg_base:.claude/settings.json" 2>/dev/null || return 1
                s=$(lg_git show "$lg_base:.claude/settings.json" 2>/dev/null) \
                    || refuse list "cannot read .claude/settings.json from $tp_branch in $lg_dir" ;;
            *)
                s=$("$gh_bin" api "repos/$tp_nwo/contents/.claude/settings.json?ref=$tp_branch" \
                    -H 'Accept: application/vnd.github.raw' 2>&1) || r=$?
                if [ "$r" -ne 0 ]; then
                    case "$s" in *"HTTP 404"*) return 1 ;; esac
                    refuse list "cannot read .claude/settings.json from $tp_nwo@$tp_branch (gh exit $r)"
                fi ;;
        esac
        settings_adopted "$s"
    }
    core_check() {
        local pats p
        [ -e "$core" ] || return 0
        pats=$(tr -d '\r' < "$core" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -Ev '^(#|$)') \
            || refuse list "cannot read the core list $core"
        while IFS= read -r p; do
            grep -qxF -e "$p" "$tmp" && continue
            grep -qE -e "$p" <<< "$1"
            case $? in
                0) adopted && refuse list "core-missing $p"; return 0 ;;
                1) ;;
                *) refuse list "the core list $core has an invalid pattern" ;;
            esac
        done <<EOF
$pats
EOF
    }
    tmp=$(mktemp "${TMPDIR:-/tmp}/mog-trust.XXXXXX") || refuse tmp "cannot create a temp file"
    trap 'rm -f "$tmp"' EXIT
    case "$tp_pr" in
        br-*)
            unset GIT_CEILING_DIRECTORIES
            case "$tp_nwo" in
                local:/*) lg_dir=$(cd "${tp_nwo#local:}" 2>/dev/null && pwd -P) || lg_dir="" ;;
                *) lg_dir="" ;;
            esac
            [ -n "$lg_dir" ] || refuse list "change $tp_pr needs the repo id local:<git-common-dir>, got '$tp_nwo'"
            lg_git() { git --git-dir="$lg_dir" "$@"; }
            lg_anchor=$(git -C "$anchor" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || lg_anchor=""
            [ -n "$lg_anchor" ] && lg_anchor=$(cd "$lg_anchor" 2>/dev/null && pwd -P) || lg_anchor=""
            lg_base=$(lg_git rev-parse --verify --quiet "refs/heads/$tp_branch^{commit}" 2>/dev/null) \
                || refuse list "cannot read branch $tp_branch in $lg_dir"
            if ! lg_git cat-file -e "$lg_base:scripts/ci/ci-trust-paths.txt" 2>/dev/null; then
                if [ -n "$lg_anchor" ] && [ "$lg_anchor" != "$lg_dir" ]; then
                    adopted \
                        && refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_branch in $lg_dir, an adopted repo (listed in himmel-adopted.json, or its .claude/settings.json wires the himmel chain or sets env.HIMMEL_REPO)"
                    printf 'not-adopted\n'
                    exit 0
                fi
                refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_branch in $lg_dir, the anchor's own repo"
            fi
            raw=$(lg_git show "$lg_base:scripts/ci/ci-trust-paths.txt" 2>/dev/null) \
                || refuse list "cannot read scripts/ci/ci-trust-paths.txt from $tp_branch in $lg_dir"
            printf '%s\n' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
                | grep -Ev '^(#|$)' > "$tmp"
            [ -s "$tmp" ] || refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has no patterns"
            grep -E -f "$tmp" </dev/null >/dev/null 2>&1
            [ "$?" -eq 2 ] && refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has an invalid pattern"
            [ "$(lg_git rev-parse --verify --quiet "$tp_sha^{commit}" 2>/dev/null)" = "$tp_sha" ] \
                || refuse files "change $tp_pr's head $tp_sha is not a commit in $lg_dir"
            files=$(lg_git -c core.quotePath=false diff --no-renames --name-only -z "$lg_base...$tp_sha" 2>/dev/null \
                | tr '\n\000' '\001\n'; exit "${PIPESTATUS[0]}") \
                || refuse files "cannot list change $tp_pr's changed files"
            case "$files" in
                *$'\001'*) refuse files "change $tp_pr has a changed path holding a newline or \\001" ;;
            esac
            hit=$(printf '%s\n' "$files" | grep -v '^$' | grep -E -f "$tmp" | head -n 1)
            if [ -z "$hit" ]; then
                core_check "$files"
                printf 'none\n'
                exit 0
            fi
            if [ "$lg_anchor" = "$lg_dir" ]; then
                tip=$lg_base
            else
                tip=$(GIT_TERMINAL_PROMPT=0 git -C "$anchor" ls-remote origin HEAD 2>/dev/null | awk 'NR==1{print $1}')
            fi
            if [ -z "$tip" ] || ! git -C "$anchor" merge-base --is-ancestor "$tip" HEAD 2>/dev/null; then
                refuse anchor "change $tp_pr touches trust path $hit and the anchor $anchor is behind $tp_branch (or origin is unreadable) — update the primary checkout, then re-run"
            fi
            printf 'hit %s\n' "$hit"
            exit 0 ;;
    esac
    rc=0
    raw=$("$gh_bin" api "repos/$tp_nwo/contents/scripts/ci/ci-trust-paths.txt?ref=$tp_branch" \
        -H 'Accept: application/vnd.github.raw' 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then
        case "$raw" in
            *"HTTP 404"*)
                other_repo || refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_nwo@$tp_branch, and the harness anchor's origin does not prove it is another repo"
                adopted \
                    && refuse list "scripts/ci/ci-trust-paths.txt is missing on $tp_nwo@$tp_branch, an adopted repo (listed in himmel-adopted.json, or its .claude/settings.json wires the himmel chain or sets env.HIMMEL_REPO)"
                printf 'not-adopted\n'
                exit 0 ;;
            *) refuse list "cannot read scripts/ci/ci-trust-paths.txt from $tp_nwo@$tp_branch (gh exit $rc)" ;;
        esac
    fi
    printf '%s\n' "$raw" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
        | grep -Ev '^(#|$)' > "$tmp"
    [ -s "$tmp" ] || refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has no patterns"
    grep -E -f "$tmp" </dev/null >/dev/null 2>&1
    [ "$?" -eq 2 ] && refuse list "scripts/ci/ci-trust-paths.txt on $tp_branch has an invalid pattern"
    files=$(pr_files "$tp_nwo" "$tp_pr" "$tp_sha") || { printf '%s\n' "$files"; exit 2; }
    hit=$(printf '%s\n' "$files" | tr '\t' '\n' | grep -v '^$' | grep -E -f "$tmp" | head -n 1)
    if [ -z "$hit" ]; then
        core_check "$(printf '%s\n' "$files" | tr '\t' '\n')"
        printf 'none\n'
        exit 0
    fi
    tip=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        GIT_TERMINAL_PROMPT=0 git -C "$anchor" ls-remote origin HEAD 2>/dev/null | awk 'NR==1{print $1}')
    if [ -z "$tip" ] || ! (unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
            git -C "$anchor" merge-base --is-ancestor "$tip" HEAD 2>/dev/null); then
        refuse anchor "PR #$tp_pr touches trust path $hit and the anchor $anchor is behind origin (or origin is unreadable) — pull the primary checkout, then re-run"
    fi
    printf 'hit %s\n' "$hit"
)

go_key_file() {
    printf '%s/.config/himmel/go-hmac.key\n' "${HOME:-}"
}

go_key_ensure() {
    local key kdir tmp
    [ -n "${HOME:-}" ] || { echo "go_key_ensure: HOME is unset - cannot locate the GO key" >&2; return 1; }
    key=$(go_key_file)
    if [ ! -e "$key" ]; then
        command -v openssl >/dev/null 2>&1 || { echo "go_key_ensure: openssl is required to mint the GO key" >&2; return 1; }
        kdir=$(dirname "$key")
        ( umask 077 && mkdir -p "$kdir" ) 2>/dev/null || true
        tmp=$(umask 077 && mktemp "$kdir/.go-hmac.XXXXXX" 2>/dev/null) || tmp=""
        if [ -n "$tmp" ]; then
            ( umask 077; openssl rand -hex 32 > "$tmp" ) 2>/dev/null || true
            if grep -qxE '[0-9a-f]{64}' "$tmp" 2>/dev/null; then
                # prim-ok: mv -n never clobbers a key another process minted first; atomic_write would replace it
                mv -n "$tmp" "$key" 2>/dev/null || true
            fi
            rm -f "$tmp" 2>/dev/null || true
        fi
    fi
    grep -qxE '[0-9a-f]{64}' "$key" 2>/dev/null \
        || { echo "go_key_ensure: no valid GO key at $key (absent, or not 64 lowercase hex chars)" >&2; return 1; }
}

go_mac() {
    local nwo="$3"
    [ -n "$nwo" ] || return 1
    case "$1" in
        br-*)
            if [ -n "${4:-}" ]; then
                go_msg_mac himmel-go-br-trust-v1 "$nwo|$1|$2|$4"
            else
                go_msg_mac himmel-go-br-v1 "$nwo|$1|$2"
            fi
            return ;;
    esac
    case "${5:-}" in
        '') ;;
        yes|no)
            if [ -n "${4:-}" ]; then
                go_msg_mac himmel-go-ct-trust-v1 "$nwo|$1|$2|$4|$5"
            else
                go_msg_mac himmel-go-ct-v1 "$nwo|$1|$2|$5"
            fi
            return ;;
        *) return 1 ;;
    esac
    if [ -n "${4:-}" ]; then
        go_msg_mac himmel-go-trust-v1 "$nwo|$1|$2|$4"
    else
        go_msg_mac himmel-go-v2 "$nwo|$1|$2"
    fi
}

go_msg_mac() {
    local key="" kfile i b hx ipad="" opad="" inner="" msg
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    msg="$1|$2"
    [ -n "${HOME:-}" ] || return 1
    kfile=$(go_key_file)
    [ -f "$kfile" ] && [ -r "$kfile" ] || return 1
    IFS= read -r key < "$kfile" || [ -n "$key" ] || return 1
    case "$key" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#key}" -eq 64 ] || return 1
    command -v openssl >/dev/null 2>&1 || return 1
    key="${key}$(printf '%064d' 0)"
    i=0
    while [ "$i" -lt 128 ]; do
        b=$((16#${key:$i:2}))
        printf -v hx '\\x%02x' $((b ^ 0x36)); ipad="$ipad$hx"
        printf -v hx '\\x%02x' $((b ^ 0x5c)); opad="$opad$hx"
        i=$((i + 2))
    done
    # shellcheck disable=SC2059  # the format IS the \x-escaped pad bytes
    inner=$({ printf "$ipad"; printf '%s' "$msg"; } \
        | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n')
    [ "${#inner}" -eq 64 ] || return 1
    inner=$(printf '%s' "$inner" | sed 's/../\\x&/g')
    # shellcheck disable=SC2059  # as above: \x-escaped digest bytes
    inner=$({ printf "$opad"; printf "$inner"; } \
        | openssl dgst -sha256 -binary | od -An -v -tx1 | tr -d ' \n')
    [ "${#inner}" -eq 64 ] || return 1
    printf '%s\n' "$inner"
}

_go_sha256() {
    local h
    h=$({ sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || openssl dgst -sha256 -r 2>/dev/null; } | awk '{print $1}') || return 1
    case "$h" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#h}" -eq 64 ] || return 1
    printf '%s\n' "$h"
}

go_verdict_mac() {
    local hash
    hash=$(_go_sha256) || return 1
    go_msg_mac himmel-verdict-v1 "$1|$2|$3|$hash"
}

go_verdict_mac_ok() {
    go_verdict_snapshot "$1" || return 1
    go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$2" "$3" "$4"
}

go_verdict_snapshot() {
    local tmp size kept
    GO_VERDICT_SNAP=""
    tmp=$(mktemp "${TMPDIR:-/tmp}/go-verdict-snap.XXXXXX") || return 1
    if cat "$1" > "$tmp" 2>/dev/null; then
        size=$(wc -c < "$tmp" | tr -d ' ')
        kept=$(tr -d '\000' < "$tmp" | wc -c | tr -d ' ')
        if [ "$size" = "$kept" ]; then
            GO_VERDICT_SNAP=$(cat "$tmp"; printf x)
            GO_VERDICT_SNAP=${GO_VERDICT_SNAP%x}
        fi
    fi
    rm -f "$tmp"
    [ -n "$GO_VERDICT_SNAP" ]
}

go_verdict_mac_ok_text() {
    local got want
    got=$(printf '%s' "$1" | tail -n 1 | tr -d '\r')
    case "$got" in 'mac: '*) got=${got#mac: } ;; *) return 1 ;; esac
    case "$got" in ''|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#got}" -eq 64 ] || return 1
    want=$(printf '%s' "$1" | sed '$d' | go_verdict_mac "$2" "$3" "$4") || return 1
    [ -n "$want" ] && [ "$got" = "$want" ]
}

_go_in_harness() {
    local a b
    a=$(
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
    ) || return 1
    b=$(
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES
        git -C "$2" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
    ) || return 1
    [ -n "$a" ] && [ "$a" = "$b" ]
}

go_resolve_root() {
    local anchor="$1" live="${HANDOVER_DIR:-}" cfg=""
    if [ -n "$live" ] && ! _go_in_harness "$live" "$anchor"; then
        handover_root
        return
    fi
    cfg=$(
        unset HANDOVER_DIR
        # shellcheck source=scripts/lib/load-dotenv.sh
        # shellcheck disable=SC1091
        . "$anchor/scripts/lib/load-dotenv.sh" >/dev/null 2>&1 || exit 0
        load_dotenv --root "$(_load_dotenv_primary_for "$anchor" 2>/dev/null)" HANDOVER_DIR >/dev/null 2>&1
        printf '%s' "${HANDOVER_DIR:-}"
    )
    if [ -n "$cfg" ]; then
        ( HANDOVER_DIR="$cfg"; handover_root )
        return
    fi
    handover_root
}

parse_ready_line() {
    local LC_ALL=C
    local line="${1%$'\r'}" pre id end kind="" cid="" sha=""
    pre='^(- )?([0-9]{1,2}:[0-9]{2}[[:blank:]]+)?'
    id='#?([0-9]{2,}|br-[a-z0-9._-]+)'
    end='([^A-Za-z0-9_-]|$)'
    if [[ $line =~ ${pre}READY[[:blank:]]+${id}[[:blank:]]+([0-9a-f]{7,40})${end} ]]; then
        kind=READY; cid=${BASH_REMATCH[3]}; sha=${BASH_REMATCH[4]}
    elif [[ $line =~ ${pre}MERGED[[:blank:]]+${id}\.*([^A-Za-z0-9._-]|$) ]]; then
        kind=MERGED; cid=${BASH_REMATCH[3]}
    else
        return 1
    fi
    while [ "${cid%.}" != "$cid" ]; do cid=${cid%.}; done
    [ "$cid" != br- ] || return 1
    printf '%s\t%s\t%s\n' "$kind" "$cid" "$sha"
}

_go_harness_ref() {
    local LC_ALL=C
    local url nwo dbranch=""
    url=$(git -C "$1" remote get-url origin 2>/dev/null) || url=""
    nwo=$(printf '%s' "$url" | sed -nE 's#^(https?://([^/@]+@)?[^/]+/|ssh://([^/@]+@)?[^/]+/|[^/@:]+@[^/:]+:)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)$#\4#p')
    nwo=${nwo%.git}
    case "$nwo" in
        ''|*[!A-Za-z0-9._/-]*|*/*/*) return 1 ;;
    esac
    dbranch=$("${GH:-gh}" repo view "$nwo" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null) || dbranch=""
    case "$dbranch" in ''|*[[:space:]]*) return 1 ;; esac
    printf '%s %s\n' "$nwo" "$dbranch"
}

go_adapter_entry() {
    local LC_ALL=C
    local anchor="$1" target="$2" gh_bin=${GH:-gh} ref nwo dbranch raw br key
    case "$target" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') target="" ;;
        */*) ;;
        *) target="" ;;
    esac
    if [ -z "$target" ]; then
        printf 'the repo '"'"'%s'"'"' is not an owner/name.\n' "$2"
        return 2
    fi
    if ! ref=$(_go_harness_ref "$anchor"); then
        printf 'cannot resolve the harness repo from the origin remote of %s and its default branch, so the himmel-adapters allowlist cannot be read.\n' "$anchor"
        return 2
    fi
    nwo=${ref%% *} dbranch=${ref#* }
    if [ "$(printf '%s' "$target" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; then
        printf '%s is the harness repo itself, not a fork - its PRs go through go.sh and merge-on-green.sh.\n' "$target"
        return 2
    fi
    raw=$("$gh_bin" api "repos/$nwo/contents/scripts/guardrails/himmel-adapters.json?ref=$dbranch" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null) || raw=""
    br=$(printf '%s' "$raw" | jq -r --arg n "$target" \
        'def ok: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._/-]*\\z");[.[]? | select(.nwo == $n)] | if length == 1 and .[0].merge_allowed == true then (.[0] | if has("pin_branch") then (if (.pin_branch | ok) then "p:" + .pin_branch else "p:" end) else "h:" + ((.himmel_branch // "") | if ok then . else "" end) end) else "" end' 2>/dev/null) || br=""
    key=himmel_branch
    case "$br" in p:*) key=pin_branch ;; esac
    br=${br#[ph]:}
    case "$br" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._/-]*|*..*)
            printf '%s is not a himmel adapter with merge_allowed true (or its %s is unreadable) in scripts/guardrails/himmel-adapters.json on %s@%s - the chief merges only allowlisted forks.\n' "$target" "$key" "$nwo" "$dbranch"
            return 2 ;;
    esac
    printf '%s\n' "$br"
}

go_adopted_entry() {
    local LC_ALL=C
    local anchor="$1" target="$2" gh_bin=${GH:-gh} ref nwo dbranch raw ok tbranch
    case "$target" in
        */*/*|/*|*/|*[!A-Za-z0-9._/-]*|'') target="" ;;
        */*) ;;
        *) target="" ;;
    esac
    if [ -z "$target" ]; then
        printf 'the repo '"'"'%s'"'"' is not an owner/name.\n' "$2"
        return 2
    fi
    if ! ref=$(_go_harness_ref "$anchor"); then
        printf 'cannot resolve the harness repo from the origin remote of %s and its default branch, so the himmel-adopted allowlist cannot be read.\n' "$anchor"
        return 2
    fi
    nwo=${ref%% *} dbranch=${ref#* }
    if [ "$(printf '%s' "$target" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$nwo" | LC_ALL=C tr '[:upper:]' '[:lower:]')" ]; then
        printf '%s is the harness repo itself, not an adopted repo - its PRs go through go.sh and merge-on-green.sh.\n' "$target"
        return 2
    fi
    raw=$("$gh_bin" api "repos/$nwo/contents/scripts/guardrails/himmel-adopted.json?ref=$dbranch" \
        -H 'Accept: application/vnd.github.raw' 2>/dev/null) || raw=""
    ok=$(printf '%s' "$raw" | jq -r --arg n "$target" \
        'if type == "array" then ([.[] | select(type == "object" and .nwo == $n)] | if length == 1 and .[0].merge_allowed == true then "yes" else "" end) else "" end' 2>/dev/null) || ok=""
    if [ "$ok" != yes ]; then
        printf '%s is not an adopted repo with merge_allowed true in scripts/guardrails/himmel-adopted.json on %s@%s (missing, unreadable, not an array, or the repo is listed twice) - the chief signs only allowlisted repos.\n' "$target" "$nwo" "$dbranch"
        return 2
    fi
    tbranch=$("$gh_bin" repo view "$target" --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null) || tbranch=""
    case "$tbranch" in
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._/-]*|*..*)
            printf 'cannot read the default branch of %s, the only base its GO may land on.\n' "$target"
            return 2 ;;
    esac
    printf '%s\n' "$tbranch"
}

go_fork_ready() {
    local target="$1" pr="$2" gh_bin=${GH:-gh} view mss chk th
    view=$("$gh_bin" pr view "$pr" --repo "$target" --json mergeStateStatus,statusCheckRollup 2>/dev/null) || view=""
    mss=$(printf '%s' "$view" | jq -r '.mergeStateStatus // ""' 2>/dev/null) || mss=""
    if [ "$mss" != "CLEAN" ]; then
        printf 'it is not ready to merge: mergeStateStatus is '"'"'%s'"'"', not CLEAN (checks pending or red, conflicts, behind base or blocked).\n' "$mss"
        return 2
    fi
    chk=$(printf '%s' "$view" | jq -r '(.statusCheckRollup // []) as $r | if ($r | type) != "array" then "x x" else "\($r | length) \([$r[] | select((type == "object" and (((.status | type) == "string" and .status == "COMPLETED") or ((.state | type) == "string" and .state != "PENDING" and .state != "EXPECTED"))) | not)] | length)" end' 2>/dev/null) || chk=""
    case "$chk" in
        "0 0") printf 'it is not ready to merge: the PR has no registered check yet, so CLEAN does not prove a green build (a fork with no CI is refused).\n'; return 2 ;;
        *" 0") ;;
        *) printf 'it is not ready to merge: its checks are pending or unreadable (check count and pending count read: '"'"'%s'"'"').\n' "$chk"; return 2 ;;
    esac
    # shellcheck disable=SC2016  # a GraphQL query, not a shell expansion
    th=$("$gh_bin" api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100){pageInfo{hasNextPage} nodes{isResolved}}}}}' \
        -f o="${target%%/*}" -f r="${target#*/}" -F n="$pr" 2>/dev/null \
        | jq -r '.data.repository.pullRequest.reviewThreads | "\([.nodes[] | select(.isResolved | not)] | length) \(.pageInfo.hasNextPage)"' 2>/dev/null) || th=""
    if [ "$th" != "0 false" ]; then
        printf 'it is not ready to merge: unresolved review threads or an unreadable thread count (unresolved count and has-next-page read: '"'"'%s'"'"', need '"'"'0 false'"'"').\n' "$th"
        return 2
    fi
}
