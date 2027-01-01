#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+, jq only
# (no sha256sum/shasum requirement of its own -- prov_sha_file/prov_sha_json,
# reused from provenance.sh, bring their own hasher fallback).

# shellcheck disable=SC2317  # the exit is reached only when EXECUTED rather than sourced
if [ -n "${_PROV_READ_LIB_LOADED:-}" ]; then return 0 2>/dev/null || exit 0; fi
_PROV_READ_LIB_LOADED=1

_PROVREAD_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_provread_guarded() {
    if declare -F guarded >/dev/null 2>&1; then guarded "$@"; else "$@"; fi
}
# shellcheck source=scripts/lib/provenance.sh
. "$_PROVREAD_LIB_DIR/provenance.sh"
# shellcheck source=scripts/lib/provenance-identity.sh
. "$_PROVREAD_LIB_DIR/provenance-identity.sh"

_provread_err() { printf 'provenance-read: %s\n' "$*" >&2; }

read -r -d '' _PROVREAD_LOAD_JQ <<'JQ'
def is_row($p): ($p|type)=="object" and ($p|has("op")) and (($p.op)|type=="string");
. as $raw
| ($raw | split("\n")) as $rawlines
| (if (($rawlines|length) > 0 and ($rawlines[-1] == "")) then $rawlines[0:-1] else $rawlines end) as $lines
| ([ range(0; ($lines|length)) as $i
     | ($lines[$i]) as $l
     | (try ($l | fromjson) catch null) as $p
     | if ($p != null and is_row($p)) then ($p + {_line: ($i+1)}) else null end
   ]) as $parsed
| ([$parsed[] | select(. != null)]) as $valid
| ($lines | length) as $total
| ($valid | length) as $nvalid
| ($total - $nvalid) as $bad
| ( if $nvalid == 0 then
      {state:"unparsable", reason:"no valid rows in the ledger", rows:$nvalid, bad_rows:$bad, partial:0}
    elif ($valid[0].op != "install-begin") then
      {state:"unparsable", reason:"the first row is not install-begin", rows:$nvalid, bad_rows:$bad, partial:0}
    else
      ([$valid[] | select(.op=="install-begin")]) as $begins
      | ([$begins[] | select((.home // "") != $home)] | first) as $foreign
      | if $foreign != null then
          {state:"foreign", reason:("ledger home " + ($foreign.home // "?") + " does not match current home " + $home),
           rows:$nvalid, bad_rows:$bad, partial:0}
        else
          ($begins[-1]) as $lastbegin
          | ([$valid[] | select(.op=="install-end") | .iid]) as $endids
          | (if ($endids | index($lastbegin.iid)) then 0 else 1 end) as $partial
          | {state:"ok",
             reason:(if $partial==1 then "the last install did not finish (no install-end); proceeding" else "" end),
             rows:$nvalid, bad_rows:$bad, partial:$partial}
        end
    end
  ) as $header
| $header, (if $header.state=="ok" then $valid[] else empty end)
JQ

read -r -d '' _PROVREAD_FOLD_JQ <<'JQ'
# git-hook is not a register kind: a hook is a file, and a
# writer that lands will record it as kind file.
def is_register_kind: . as $k | (["plugin","marketplace","mcp","collection","job","unit","tool"] | index($k)) != null;
def presha(r): if (r|has("pre"))|not then null elif r.pre.state=="absent" then "ABSENT" else r.pre.sha end;
def extra_fields(r): r | del(.t,.iid,.op,.kind,.path,.unit,.scope,.class,.pre,.post,.snap,.snap_skip,.writer,.manifest_row,._line);
def refline(r): (r.iid) + ":" + ((r._line)|tostring);
def eff_pre_of($N):
  if ($N|length)==0 then null
  else
    ( reduce range(1;($N|length)) as $i
        ( {pre:$N[0].pre};
          if presha($N[$i]) != (($N[$i-1].post.sha) // null) then {pre:$N[$i].pre} else . end
        )
    ).pre
  end;
def group_key(r):
  # A register-kind unit installed at two scopes in the same
  # round (project then user) must fold SEPARATELY -- otherwise the folded
  # record's .path (first row) and .fields (last row, cli_scope/project_path)
  # come from different scopes, and only one scope's file is ever touched at
  # apply. A row with no .scope at all (legacy) still keys on "" and folds
  # with other scope-less rows exactly as before.
  if (r.kind|is_register_kind) then ["reg", r.kind, (r.unit // ""), (r.scope // "")]
  else ["path", (r.path // ""), (r.unit // "")]
  end;
def build_chains($rows):
  reduce $rows[] as $row
    ( [];
      . as $chains
      | (presha($row)) as $ps
      | ([range(0;($chains|length)) | select($chains[.].cur == $ps)] | first) as $idx
      | if $idx != null then
          $chains | .[$idx] = {eff_pre: $chains[$idx].eff_pre, cur: $row.post.sha, last: $row, ops: ($chains[$idx].ops + [$row.op]), cc: ($chains[$idx].cc or ($row.container_created == true))}
        else
          $chains + [{eff_pre: (if ($row|has("pre")) then $row.pre else null end), cur: $row.post.sha, last: $row, ops: [$row.op], cc: ($row.container_created == true)}]
        end
    );
(map(select(.kind=="json-elem"))) as $elemrows
| (map(select(.kind!="json-elem"))) as $otherrows
| ( $otherrows | group_by(group_key(.)) | map(
      . as $rows
      | ($rows[0].kind) as $kind
      | ($kind|is_register_kind) as $isreg
      | ($rows | map(select(.op != "noop"))) as $N
      | ($rows[-1]) as $lastRow
      | (if ($N|length) > 0 then $N[-1] else $lastRow end) as $lastForFields
      | {
          key: group_key($rows[0]), kind: $kind,
          path: ($rows[0].path // null), unit: ($rows[0].unit // null),
          class: ($lastForFields.class // null), scope: ($lastForFields.scope // null), row: ($lastForFields.manifest_row // null),
          governed: (($N|length) > 0),
          preexisted_only: (if ($N|length)==0 then ($rows | any(.preexisted==true)) else false end),
          ours: (if $isreg then ($rows | any(.preexisted==false)) else null end),
          # The identities himmel recorded for registrations
          # IT created. A later preexisted=true row (a re-run over a
          # registration the user re-pointed) must never join this set.
          ours_ids: (if $isreg then ([ $rows[] | select(.preexisted==false and .identity_v!=null and .post.sha!=null) | .post.sha ] | unique) else null end),
          # the same rule for a legacy row's recorded post (the collection
          # path-sha salvage, §5): only rows that created the registration
          ours_posts: (if $isreg then ([ $rows[] | select(.preexisted==false and .post.sha!=null) | .post.sha ] | unique) else null end),
          eff_pre: (if ($N|length)>0 then eff_pre_of($N) else null end),
          eff_post: (if ($N|length)>0 then $N[-1].post else $lastRow.post end),
          # The snap of the row that produced eff_post (null when that
          # row predates snapshots or carries snap:null -- readers treat both alike)
          eff_snap: (($lastForFields.snap // null)),
          fields: extra_fields($lastForFields),
          ref: refline($lastForFields),
          ops: [$rows[]|.op]
        }
  ) ) as $foldOther
| ( $elemrows | group_by([(.path//""),(.unit//"")]) | map(
      . as $rows
      | ($rows[0].path) as $path | ($rows[0].unit) as $unit
      | ($rows | map(select(.op != "noop"))) as $nonnoop
      | build_chains($nonnoop) as $chains
      | ($chains | map(.cur)) as $curs
      | ( $chains | map(
            {
              key: [$path, $unit, .cur], kind:"json-elem", path:$path, unit:$unit,
              class: (.last.class // null), scope: (.last.scope // null), row: (.last.manifest_row // null),
              governed: true, preexisted_only: false, ours: null,
              eff_pre: .eff_pre, eff_post: .last.post,
              fields: (extra_fields(.last) + {elem_sha: .cur} + (if .cc then {container_created: true} else {} end)),
              ref: refline(.last), ops: .ops
            }
        ) ) as $chainUnits
      | ( $rows
          | map(select(.op=="noop" and (has("elem_sha")) and (((.elem_sha) as $e | ($curs|index($e))) == null)))
          | group_by(.elem_sha)
          | map(
              . as $g | ($g[-1]) as $last
              | {
                  key: [$path, $unit, "noop", $last.elem_sha], kind:"json-elem", path:$path, unit:$unit,
                  class: ($last.class // null), scope: ($last.scope // null), row: ($last.manifest_row // null),
                  governed: false, preexisted_only: ($g | any(.preexisted==true)), ours: null,
                  eff_pre: null, eff_post: $last.post,
                  fields: (extra_fields($last) + {elem_sha: $last.elem_sha}),
                  ref: refline($last), ops: ["noop"]
                }
          )
        ) as $orphanUnits
      | ($chainUnits + $orphanUnits)
  ) | flatten(1) ) as $foldElem
| ($foldOther + $foldElem)[]
JQ

_provread_ptr_path() {
    jq -nc --arg p "${1:-}" \
        '$p | if . == "" then [] else (ltrimstr("/") | split("/") | map(gsub("~1";"/") | gsub("~0";"~"))) end'
}

_provread_nested_projects() {
    jq -r --arg root "$1" '(.path // "") | select(startswith($root + "/"))' | sed 's|/[^/]*$||' | LC_ALL=C sort -u | while IFS= read -r d; do
        while [ "${d#"$1"/}" != "$d" ]; do
            [ ! -e "$d/.git" ] || printf '%s\n' "$d"
            d="${d%/*}"
        done
    done | LC_ALL=C sort -u | jq -R -s -c 'split("\n") | map(select(. != ""))'
}

prov_read_load() {
    PROV_READ_STATE="" PROV_READ_REASON="" PROV_READ_ROWS=0 PROV_READ_BAD_ROWS=0 PROV_READ_PARTIAL=0 PROV_READ_PROJECT="${1:-}"
    command -v jq >/dev/null 2>&1 || { _provread_err "jq required"; return 1; }
    PROV_READ_FOLD=$(mktemp "${TMPDIR:-/tmp}/prov-read-fold.XXXXXX") || { _provread_err "mktemp failed"; return 1; }
    : > "$PROV_READ_FOLD"

    local ledger home_now
    ledger=$(prov_ledger_path) || { PROV_READ_STATE="missing"; PROV_READ_REASON="no ledger dir"; return 0; }

    if [ -L "$ledger" ]; then
        PROV_READ_STATE="unparsable"; PROV_READ_REASON="symlinked ledger at $ledger"
        return 0
    fi
    if [ ! -e "$ledger" ]; then
        PROV_READ_STATE="missing"; PROV_READ_REASON="no ledger at $ledger"
        return 0
    fi

    home_now=$(canon_path_native "${HOME:-}" 2>/dev/null) || home_now="${HOME:-}"

    local out header
    out=$(mktemp "${TMPDIR:-/tmp}/prov-read-load.XXXXXX") || { _provread_err "mktemp failed"; return 1; }
    if ! jq -R -s -c --arg home "$home_now" "$_PROVREAD_LOAD_JQ" "$ledger" > "$out" 2>/dev/null; then
        rm -f "$out"
        PROV_READ_STATE="unparsable"; PROV_READ_REASON="the ledger could not be parsed"
        return 0
    fi
    header=$(head -n1 "$out")
    PROV_READ_STATE=$(printf '%s' "$header" | jq -r '.state')
    # shellcheck disable=SC2034  # public API: read by the sourcing caller (uninstall.sh), not this file
    PROV_READ_REASON=$(printf '%s' "$header" | jq -r '.reason')
    PROV_READ_ROWS=$(printf '%s' "$header" | jq -r '.rows')
    PROV_READ_BAD_ROWS=$(printf '%s' "$header" | jq -r '.bad_rows')
    # shellcheck disable=SC2034  # public API: read by the sourcing caller (uninstall.sh), not this file
    PROV_READ_PARTIAL=$(printf '%s' "$header" | jq -r '.partial')

    if [ "$PROV_READ_STATE" = "ok" ]; then
        local _fold_rc0 _fold_rc1 _fold_rc2 _nested='[]'
        [ -z "${PROV_READ_PROJECT:-}" ] || _nested=$(tail -n +2 "$out" | _provread_nested_projects "$PROV_READ_PROJECT")
        tail -n +2 "$out" | jq -c --arg root "${PROV_READ_PROJECT:-}" --argjson nested "${_nested:-null}" '
            select(.op as $o | (["create","replace","insert","append","register","link","noop"] | index($o)) != null)
            | select($root == "" or ((.path // "") as $p | ($p | startswith($root + "/")) and ([$nested[] as $n | $p | startswith($n + "/")] | any | not))
                or (.manifest_row == "workspace-trust" and ((.unit // "") | split("/") | index($root | gsub("~";"~0") | gsub("/";"~1"))) != null))' \
            | jq -s -c "$_PROVREAD_FOLD_JQ" > "$PROV_READ_FOLD" 2>/dev/null
        _fold_rc0="${PIPESTATUS[0]}" _fold_rc1="${PIPESTATUS[1]}" _fold_rc2="${PIPESTATUS[2]}"
        if [ "$_fold_rc0" -ne 0 ] || [ "$_fold_rc1" -ne 0 ] || [ "$_fold_rc2" -ne 0 ]; then
            PROV_READ_STATE="unparsable"
            # shellcheck disable=SC2034  # public API: read by the sourcing caller (uninstall.sh), not this file
            PROV_READ_REASON="the ledger could not be folded"
            : > "$PROV_READ_FOLD"
        fi
    fi
    rm -f "$out"
    return 0
}

prov_read_cleanup() {
    [ -n "${PROV_READ_FOLD:-}" ] && [ -d "$PROV_READ_FOLD.identity.d" ] && rm -rf "$PROV_READ_FOLD.identity.d"
    [ -n "${PROV_READ_FOLD:-}" ] && [ -f "$PROV_READ_FOLD" ] && rm -f "$PROV_READ_FOLD"
    PROV_READ_FOLD=""
}

prov_read_units() {
    local path="" row="" kinds="[]" have_path=0 have_row=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --path) path=$(_prov_abs_path "$2" 2>/dev/null || printf '%s' "$2"); have_path=1; shift 2 ;;
            --row)  row="$2"; have_row=1; shift 2 ;;
            --kind) kinds=$(jq -nc --argjson acc "$kinds" --arg k "$2" '$acc + [$k]'); shift 2 ;;
            *) _provread_err "prov_read_units: unknown option $1"; return 2 ;;
        esac
    done
    [ -n "${PROV_READ_FOLD:-}" ] || return 0
    [ -f "$PROV_READ_FOLD" ] || { _provread_err "the install record read at the start is gone"; return 1; }
    jq -c --arg path "$path" --argjson havepath "$have_path" --arg row "$row" --argjson haverow "$have_row" --argjson kinds "$kinds" \
        'select(($havepath==0) or (.path == $path))
         | select(($haverow==0) or ((.row // "") == $row))
         | select(($kinds|length)==0 or (.kind as $k | ($kinds | index($k)) != null))' \
        "$PROV_READ_FOLD"
}

_provread_json_present() {
    local file="$1" ptr="$2" patharr
    if [ ! -f "$file" ] || [ -L "$file" ]; then printf '{"present":false}'; return 0; fi
    patharr=$(_provread_ptr_path "$ptr") || return 1
    jq -c --argjson p "$patharr" '
        def haspath($p):
          if ($p|length)==0 then true
          else reduce $p[0:-1][] as $k (.; if (type=="object" and has($k)) then .[$k] else null end)
               | (type=="object") and has($p[-1])
          end;
        if haspath($p) then {present:true, value:getpath($p)} else {present:false} end
    ' "$file" 2>/dev/null || printf '{"present":false}'
}

_provread_json_elem_locate() {
    local container="$1" elemsha="$2" n i elem esha sub m j sj
    n=$(printf '%s' "$container" | jq -r 'if type=="array" then length else 0 end')
    i=0
    while [ "$i" -lt "$n" ]; do
        elem=$(printf '%s' "$container" | jq -c ".[$i]")
        esha=$(prov_sha_json "$elem") || return 2
        if [ "$esha" = "$elemsha" ]; then printf '[%d]' "$i"; return 0; fi
        sub=$(printf '%s' "$elem" | jq -c 'if (type=="object" and has("hooks") and (.hooks|type=="array")) then .hooks else null end')
        if [ "$sub" != "null" ]; then
            m=$(printf '%s' "$sub" | jq -r 'length')
            j=0
            while [ "$j" -lt "$m" ]; do
                sj=$(printf '%s' "$sub" | jq -c ".[$j]")
                esha=$(prov_sha_json "$sj") || return 2
                if [ "$esha" = "$elemsha" ]; then printf '[%d,"hooks",%d]' "$i" "$j"; return 0; fi
                j=$((j + 1))
            done
        fi
        i=$((i + 1))
    done
    return 1
}

_provread_json_elem_find() {
    local rc=0
    _provread_json_elem_locate "$2" "$3" || rc=$?
    [ "$rc" -ne 2 ] || { _provread_err "could not compute the checksum of an entry in $1, so nothing is changed there"; return 1; }
}

prov_read_current() {
    local u="$1" kind path ptr elemsha
    kind=$(printf '%s' "$u" | jq -r '.kind')
    path=$(printf '%s' "$u" | jq -r '.path // ""')
    case "$kind" in
        file)
            if [ -L "$path" ]; then printf 'SYMLINK'
            elif [ -f "$path" ]; then prov_sha_file "$path"
            else printf 'ABSENT'
            fi
            ;;
        json-key)
            ptr=$(printf '%s' "$u" | jq -r '.unit // ""')
            local pj present value
            pj=$(_provread_json_present "$path" "$ptr")
            present=$(printf '%s' "$pj" | jq -r '.present')
            if [ "$present" = "true" ]; then
                value=$(printf '%s' "$pj" | jq -c '.value')
                prov_sha_json "$value"
            else
                printf 'ABSENT'
            fi
            ;;
        json-elem)
            ptr=$(printf '%s' "$u" | jq -r '.unit // ""')
            elemsha=$(printf '%s' "$u" | jq -r '.fields.elem_sha // .eff_post.sha // ""')
            local pj present container rc=0
            pj=$(_provread_json_present "$path" "$ptr")
            present=$(printf '%s' "$pj" | jq -r '.present')
            if [ "$present" != "true" ]; then printf 'ABSENT'; return 0; fi
            container=$(printf '%s' "$pj" | jq -c '.value')
            _provread_json_elem_locate "$container" "$elemsha" >/dev/null || rc=$?
            case "$rc" in
                0) printf '%s' "$elemsha" ;;
                1) printf 'ABSENT' ;;
                *) return 1 ;;
            esac
            ;;
        block)
            local ext erc
            ext=$(bash "$_PROVREAD_LIB_DIR/unwire-user-claude-md.sh" --extract "$path" 2>/dev/null); erc=$?
            case "$erc" in
                0) prov_sha_text "$ext" ;;
                3) printf 'ABSENT' ;;
                *) printf 'MALFORMED' ;;
            esac
            ;;
        *)
            printf 'ABSENT'
            ;;
    esac
}

_provread_register_verdict() {
    local u="$1" kind="$2" ids live rc live_sha
    ids=$(printf '%s' "$u" | jq -c '.ours_ids // []')
    if [ "$ids" != "[]" ]; then
        live=$(prov_identity_live "$kind" "$u"); rc=$?
        if [ "$rc" -eq 0 ]; then
            case "$live" in
                UNREADABLE) printf 'keep identity-unreadable\n'; return 0 ;;
                ABSENT)     printf 'keep already-absent\n'; return 0 ;;
            esac
            live_sha=$(prov_sha_text "$live") || { printf 'keep identity-unreadable\n'; return 0; }
            if printf '%s' "$ids" | jq -e --arg s "$live_sha" 'index($s) != null' >/dev/null 2>&1; then
                printf 'remove ours\n'
            else
                printf 'keep user-modified\n'
            fi
            return 0
        fi
    fi
    case "$kind" in
        collection) _provread_collection_salvage "$u" ;;
        *) printf 'remove ours-unverified\n' ;;
    esac
}

_provread_collection_salvage() {
    local u="$1" name posts raw_sha canon_sha
    name=$(printf '%s' "$u" | jq -r '.unit // ""')
    posts=$(printf '%s' "$u" | jq -c '.ours_posts // []')
    _provid_qmd_show "$name"
    case "$_PROVID_STATE" in
        UNREADABLE) printf 'keep identity-unreadable\n'; return 0 ;;
        ABSENT)     printf 'keep already-absent\n'; return 0 ;;
    esac
    raw_sha=$(prov_sha_text "$_PROVID_PATH")
    canon_sha=$(prov_sha_text "$(_provid_canon_path "$_PROVID_PATH")")
    if printf '%s' "$posts" | jq -e --arg a "$raw_sha" --arg b "$canon_sha" \
            'index($a) != null or index($b) != null' >/dev/null 2>&1; then
        printf 'remove ours\n'
    else
        printf 'keep user-modified\n'
    fi
}

_provread_is_container() {
    local unit
    unit=$(printf '%s' "$1" | jq -r '.unit // ""')
    case "$unit" in
        /env|/hooks) return 0 ;;
    esac
    return 1
}

_provread_container_child_clean() {
    local c="$1" v action reason backup
    v=$(prov_read_verdict "$c") || return 1
    action="${v%% *}"; reason="${v#* }"
    case "$action:$reason" in
        keep:already-base) return 0 ;;
        keep:already-absent)
            backup=$(printf '%s' "$c" | jq -r '.eff_pre.backup // empty')
            [ -z "$backup" ] && return 0
            ;;
    esac
    return 1
}

_provread_container_children_resolved() {
    local u="$1" path unit ckind cpfx children c governed found=0
    path=$(printf '%s' "$u" | jq -r '.path // ""')
    unit=$(printf '%s' "$u" | jq -r '.unit // ""')
    case "$unit" in
        /env)   ckind=json-key; cpfx="/env/" ;;
        /hooks) ckind=json-elem; cpfx="/hooks/" ;;
        *) return 1 ;;
    esac
    children=$(prov_read_units --path "$path" --kind "$ckind" \
        | jq -c --arg pfx "$cpfx" 'select((.unit // "") | startswith($pfx))')
    while IFS= read -r c; do
        [ -n "$c" ] || continue
        governed=$(printf '%s' "$c" | jq -r '.governed')
        [ "$governed" = "true" ] || continue
        found=1
        _provread_container_child_clean "$c" || return 1
    done <<EOF
$children
EOF
    [ "$found" -eq 1 ]
}

prov_read_verdict() {
    local u="$1" class kind governed ours preexisted_only cur eff_post_sha eff_pre_state backup
    class=$(printf '%s' "$u" | jq -r '.class // ""')
    kind=$(printf '%s' "$u" | jq -r '.kind')
    governed=$(printf '%s' "$u" | jq -r '.governed')
    ours=$(printf '%s' "$u" | jq -r '.ours')
    preexisted_only=$(printf '%s' "$u" | jq -r '.preexisted_only')

    if [ "$kind" = "tool" ]; then printf 'keep class-keep\n'; return 0; fi
    case "$kind" in
        unit) printf 'skip delegated-file-row\n'; return 0 ;;
        plugin|marketplace|mcp|collection|job)
            if [ "$ours" != "true" ]; then printf 'keep preexisted\n'; return 0; fi
            _provread_register_verdict "$u" "$kind"
            return 0 ;;
    esac
    if [ "$class" = "state" ]; then printf 'skip class-state\n'; return 0; fi
    if [ "$class" = "keep" ]; then printf 'keep class-keep\n'; return 0; fi
    if [ "$governed" != "true" ]; then
        if [ "$preexisted_only" = "true" ]; then printf 'keep noop-preexisted\n'
        else printf 'heuristic heuristic\n'
        fi
        return 0
    fi
    cur=$(prov_read_current "$u") || return 1
    if [ "$cur" = "ABSENT" ]; then printf 'keep already-absent\n'; return 0; fi
    if [ "$cur" = "MALFORMED" ]; then printf 'keep block-malformed\n'; return 0; fi
    eff_post_sha=$(printf '%s' "$u" | jq -r '.eff_post.sha // ""')
    if [ "$cur" != "$eff_post_sha" ]; then
        local eff_pre_sha
        eff_pre_sha=$(printf '%s' "$u" | jq -r '.eff_pre.sha // ""')
        if [ -n "$eff_pre_sha" ] && [ "$cur" = "$eff_pre_sha" ]; then
            printf 'keep already-base\n'; return 0
        fi
        if [ "$kind" = "json-key" ] && _provread_is_container "$u" && _provread_container_children_resolved "$u"; then
            printf 'surgical container-children\n'; return 0
        fi
        printf 'keep user-modified\n'; return 0
    fi
    if [ "$kind" = "block" ]; then printf 'remove ours\n'; return 0; fi
    eff_pre_state=$(printf '%s' "$u" | jq -r 'if (.eff_pre != null) and (.eff_pre.state == "absent") then "absent" else "" end')
    if [ "$eff_pre_state" = "absent" ]; then printf 'remove ours\n'; return 0; fi
    backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
    if [ -n "$backup" ] && [ -r "$backup" ]; then printf 'restore ours\n'; else printf 'keep no-backup\n'; fi
}

_provread_block_is_put_back() {
    local file unit owed
    file=$(printf '%s' "$1" | jq -r '.path')
    unit=$(printf '%s' "$1" | jq -r '.unit')
    owed=$(_PROV_READ_MODE=dry prov_read_drop_empty_if_ours "$file" "${unit#/}" --dry-run 2>&1) && [ -z "$owed" ]
}

prov_read_unit_resolved() {
    local u="$1" outcome="${2:-}" verdict action reason
    case "$outcome" in
        removed|restored) return 0 ;;
    esac
    verdict=$(prov_read_verdict "$u") || return 1
    action="${verdict%% *}"; reason="${verdict#* }"
    case "$action" in
        surgical) _provread_block_is_put_back "$u"; return ;;
    esac
    [ "$action" = "keep" ] && [ "$reason" = "already-base" ] && return 0
    return 1
}

_provread_atomic_write() {
    local target="$1" tmp mode
    tmp="$target.provread.$$.tmp"
    cat > "$tmp" || return 1
    if [ ! -s "$tmp" ] || ! jq -e . "$tmp" >/dev/null 2>&1; then
        _provread_err "_provread_atomic_write: refusing empty/invalid JSON for $target"
        rm -f "$tmp"
        return 1
    fi
    mode=$(_prov_mode "$target" 2>/dev/null) || mode=""
    [ -n "$mode" ] && chmod "$mode" "$tmp" 2>/dev/null
    _provread_guarded mv -f -- "$tmp" "$target"
}

_provread_backup_is_as_recorded() {
    local what="$1" want="$2" got
    shift 2
    got=$("$@") || { _provread_err "could not compute the checksum of the backup for $what, so it is not restored"; return 1; }
    [ "$got" = "$want" ] || { _provread_err "backup for $what does not match its recorded sha"; return 1; }
}

prov_read_apply() {
    local u="$1" action="$2" dry=0 link=0 kind path ptr
    shift 2
    while [ $# -gt 0 ]; do case "$1" in --dry-run) dry=1; shift ;; --link) link=1; shift ;; *) shift ;; esac; done
    kind=$(printf '%s' "$u" | jq -r '.kind')
    path=$(printf '%s' "$u" | jq -r '.path // ""')
    ptr=$(printf '%s' "$u" | jq -r '.unit // ""')

    case "$kind" in file|json-key|json-elem|block) ;; *) _provread_err "prov_read_apply: unsupported kind $kind"; return 2 ;; esac
    case "$action" in remove|restore) ;; *) _provread_err "prov_read_apply: action must be remove or restore"; return 2 ;; esac
    if [ "$kind" = "block" ] && [ "$action" = "restore" ]; then _provread_err "prov_read_apply: a block has no restore"; return 2; fi

    if [ "$dry" = 1 ]; then
        if [ -n "$path" ]; then printf 'DRY: would %s %s %s %s\n' "$action" "$kind" "$ptr" "$path"
        else printf 'DRY: would %s %s %s\n' "$action" "$kind" "$ptr"
        fi
        return 0
    fi

    case "$kind" in
        block)
            local block post_sha fc fc_args
            block=$(bash "$_PROVREAD_LIB_DIR/unwire-user-claude-md.sh" --extract "$path") || { _provread_err "$path: himmel's block could not be read as one intact block -- refusing to strip it"; return 1; }
            post_sha=$(printf '%s' "$u" | jq -r '.eff_post.sha // ""')
            if [ -z "$post_sha" ] || [ -z "$block" ] || [ "$(prov_sha_text "$block")" != "$post_sha" ]; then
                _provread_err "$path: block changed since it was recorded -- refusing to strip it"
                return 1
            fi
            fc_args=(--only-block "$block")
            case "$(printf '%s' "$u" | jq -r '.fields.line_end_added | tostring')" in true) fc_args+=(--line-end-added yes) ;; after-cr) fc_args+=(--line-end-added after-cr) ;; esac
            fc=$(printf '%s' "$u" | jq -r 'if .fields.file_created == null then empty else (.fields.file_created | tostring) end')
            case "$fc" in true) fc_args+=(--file-created yes) ;; false) fc_args+=(--file-created no) ;; esac
            bash "$_PROVREAD_LIB_DIR/unwire-user-claude-md.sh" "${fc_args[@]}" "$path" 0 || return 1
            return 0
            ;;
        file)
            if [ "$action" = "remove" ]; then
                if { [ -f "$path" ] && [ ! -L "$path" ]; } || { [ "$link" = 1 ] && [ -L "$path" ]; }; then _provread_guarded rm -f -- "$path" || { _provread_err "cannot remove $path"; return 1; }; fi
                return 0
            fi
            local backup mode eff_sha
            backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
            mode=$(printf '%s' "$u" | jq -r '.eff_pre.mode // empty')
            eff_sha=$(printf '%s' "$u" | jq -r '.eff_pre.sha // empty')
            if [ -z "$backup" ] || [ ! -f "$backup" ]; then _provread_err "no readable backup for $path"; return 1; fi
            local tmp
            tmp="$path.provread.$$.tmp"
            cp -p "$backup" "$tmp" || { _provread_err "cannot stage restore of $path"; return 1; }
            if [ -n "$eff_sha" ] && ! _provread_backup_is_as_recorded "$path" "$eff_sha" prov_sha_file "$tmp"; then
                rm -f "$tmp"
                return 1
            fi
            [ -n "$mode" ] && chmod "$mode" "$tmp" 2>/dev/null
            _provread_guarded mv -f -- "$tmp" "$path" || { _provread_err "cannot restore $path"; return 1; }
            return 0
            ;;
        json-key)
            local patharr
            patharr=$(_provread_ptr_path "$ptr") || return 1
            if [ ! -f "$path" ] || ! jq -e . "$path" >/dev/null 2>&1; then _provread_err "$path is not valid JSON -- refusing to modify"; return 1; fi
            if [ "$action" = "remove" ]; then
                local pcreated row
                pcreated=$(printf '%s' "$u" | jq '.fields.parent_created == true')
                row=$(printf '%s' "$u" | jq -r '.row // ""')
                jq --argjson p "$patharr" --argjson pc "$pcreated" --arg row "$row" '
                    {allowedTools: [], mcpContextUris: [], mcpServers: {}, enabledMcpjsonServers: [],
                     disabledMcpjsonServers: [], projectOnboardingSeenCount: 0,
                     hasClaudeMdExternalIncludesApproved: false, hasClaudeMdExternalIncludesWarningShown: false} as $claude_trust_defaults
                    | ($row == "workspace-trust" and ($p|length) == 3 and $p[0] == "projects") as $trust
                    | delpaths([$p])
                    | if ($pc and ($p|length) > 1 and ((getpath($p[:-1]) // null) | type == "object" and (. == {} or ($trust and (to_entries | all(.[]; . as $e | ($claude_trust_defaults | has($e.key)) and $claude_trust_defaults[$e.key] == $e.value)))))) then delpaths([$p[:-1]]) else . end
                ' "$path" | _provread_atomic_write "$path" || { _provread_err "cannot write $path"; return 1; }
            else
                local backup val canon eff_sha
                backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
                eff_sha=$(printf '%s' "$u" | jq -r '.eff_pre.sha // empty')
                if [ -z "$backup" ] || [ ! -f "$backup" ]; then _provread_err "no readable backup for $ptr in $path"; return 1; fi
                val=$(cat "$backup") || { _provread_err "cannot read backup $backup"; return 1; }
                canon=$(_prov_json_canon "$val") || { _provread_err "backup for $ptr in $path is not valid JSON"; return 1; }
                if [ -n "$eff_sha" ]; then _provread_backup_is_as_recorded "$ptr in $path" "$eff_sha" prov_sha_text "$canon" || return 1; fi
                jq --argjson p "$patharr" --argjson v "$val" 'setpath($p; $v)' "$path" | _provread_atomic_write "$path" || { _provread_err "cannot write $path"; return 1; }
            fi
            return 0
            ;;
        json-elem)
            local patharr elemsha created
            patharr=$(_provread_ptr_path "$ptr") || return 1
            elemsha=$(printf '%s' "$u" | jq -r '.fields.elem_sha // .eff_post.sha // ""')
            created=$(printf '%s' "$u" | jq -r '.fields.container_created // false')
            if [ ! -f "$path" ] || ! jq -e . "$path" >/dev/null 2>&1; then _provread_err "$path is not valid JSON -- refusing to modify"; return 1; fi
            if [ "$action" = "remove" ]; then
                local container relpath depth
                container=$(jq -c --argjson p "$patharr" 'getpath($p)' "$path")
                relpath=$(_provread_json_elem_find "$ptr of $path" "$container" "$elemsha") || return 1
                if [ -n "$relpath" ]; then
                    depth=$(printf '%s' "$relpath" | jq 'length')
                    if [ "$depth" -eq 1 ]; then
                        local idx
                        idx=$(printf '%s' "$relpath" | jq '.[0]')
                        jq --argjson p "$patharr" --argjson idx "$idx" --argjson created "$created" '
                            getpath($p) as $c
                            | (setpath($p; ([$c[0:$idx][], $c[($idx+1):][]]))) as $doc
                            | ( ($doc | getpath($p)) ) as $newc
                            | if ($created and ($newc|length)==0) then delpaths([$p]) else $doc end
                        ' "$path" | _provread_atomic_write "$path" || { _provread_err "cannot write $path"; return 1; }
                    else
                        local full stanzapath
                        full=$(jq -c -n --argjson p "$patharr" --argjson r "$relpath" '$p + $r')
                        stanzapath=$(jq -c -n --argjson p "$patharr" --argjson r "$relpath" '$p + [$r[0]]')
                        jq --argjson full "$full" --argjson sp "$stanzapath" --argjson p "$patharr" --argjson created "$created" '
                            delpaths([$full])
                            | (getpath($sp).hooks // []) as $h
                            | (if ($h|length)==0 then delpaths([$sp]) else . end)
                            | if ($created and ((getpath($p) // [])|length)==0) then delpaths([$p]) else . end
                        ' "$path" | _provread_atomic_write "$path" || { _provread_err "cannot write $path"; return 1; }
                    fi
                fi
            else
                local backup val canon container relpath eff_sha
                backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
                eff_sha=$(printf '%s' "$u" | jq -r '.eff_pre.sha // empty')
                if [ -z "$backup" ] || [ ! -f "$backup" ]; then _provread_err "no readable backup for $ptr in $path"; return 1; fi
                val=$(cat "$backup") || { _provread_err "cannot read backup $backup"; return 1; }
                canon=$(_prov_json_canon "$val") || { _provread_err "backup for $ptr in $path is not valid JSON"; return 1; }
                if [ -n "$eff_sha" ]; then _provread_backup_is_as_recorded "$ptr in $path" "$eff_sha" prov_sha_text "$canon" || return 1; fi
                container=$(jq -c --argjson p "$patharr" 'getpath($p)' "$path")
                relpath=$(_provread_json_elem_find "$ptr of $path" "$container" "$elemsha") || return 1
                [ -n "$relpath" ] || { _provread_err "current element not found in $ptr of $path"; return 1; }
                jq --argjson p "$patharr" --argjson r "$relpath" --argjson v "$val" \
                    'setpath($p + $r; $v)' "$path" | _provread_atomic_write "$path" || { _provread_err "cannot write $path"; return 1; }
            fi
            return 0
            ;;
    esac
}

PROV_READ_BLOCK_NOT_PUT_BACK=3 PROV_READ_BLOCK_WHY=""

_provread_block_stays() {
    PROV_READ_BLOCK_WHY="$3"
    _provread_err "$2 is not put back as it was: $PROV_READ_BLOCK_WHY"
    prov_read_outcome failed "$1" block-not-put-back "$4"
    return "$PROV_READ_BLOCK_NOT_PUT_BACK"
}

prov_read_drop_empty_if_ours() {
    local file="$1" key="$2" dry=0
    shift 2
    while [ $# -gt 0 ]; do case "$1" in --dry-run) dry=1; shift ;; *) shift ;; esac; done
    [ -f "$file" ] && jq -e . "$file" >/dev/null 2>&1 || return 0
    local is_empty is_absent
    is_empty=$(jq -r --arg k "$key" '(.[$k] // null) as $e | ($e != null and ($e|type)=="object" and ($e|length)==0)' "$file" 2>/dev/null)
    is_absent=$(jq -r --arg k "$key" 'has($k) | not' "$file" 2>/dev/null)
    [ "$is_empty" = "true" ] || [ "$is_absent" = "true" ] || return 0
    local cpath unit_row="" backup eff_sha null_sha empty_sha was was_sha
    cpath=$(_prov_abs_path "$file" 2>/dev/null || printf '%s' "$file")
    if [ -n "${PROV_READ_FOLD:-}" ] && [ -f "$PROV_READ_FOLD" ]; then
        unit_row=$(jq -c --arg path "$cpath" --arg unit "/$key" \
            'select(.path==$path and .unit==$unit and .governed==true and (.eff_pre != null))' \
            "$PROV_READ_FOLD" | head -n1)
    fi
    [ -n "$unit_row" ] || return 0
    if [ "$(printf '%s' "$unit_row" | jq -r '.eff_pre.state')" = "absent" ]; then
        [ "$is_empty" = "true" ] || return 0
        if [ "$dry" = 1 ]; then printf 'DRY: would remove now-empty /%s from %s\n' "$key" "$file"; return 0; fi
        jq --arg k "$key" 'del(.[$k])' "$file" | _provread_atomic_write "$file" || { _provread_err "cannot write $file"; return 1; }
        return 0
    fi
    eff_sha=$(printf '%s' "$unit_row" | jq -r '.eff_pre.sha // empty')
    backup=$(printf '%s' "$unit_row" | jq -r '.eff_pre.backup // empty')
    if [ -n "$eff_sha" ]; then
        if ! null_sha=$(prov_sha_json null) || ! empty_sha=$(prov_sha_json '{}'); then
            _provread_block_stays "$unit_row" "/$key in $file" "could not compute a checksum" "$backup"
            return
        fi
        if [ "$null_sha" != "$eff_sha" ]; then
            [ "$empty_sha" != "$eff_sha" ] && [ -n "$backup" ] || return 0
            if [ -f "$backup" ] && was=$(_prov_json_canon "$(cat "$backup")") && was_sha=$(prov_sha_text "$was") && [ "$was_sha" = "$eff_sha" ]; then return 0; fi
            _provread_block_stays "$unit_row" "/$key in $file" "the saved copy is not the recorded one: $backup" "$backup"
            return
        fi
    else
        [ -n "$backup" ] || return 0
        if [ ! -f "$backup" ] || ! was=$(_prov_json_canon "$(cat "$backup")"); then
            _provread_block_stays "$unit_row" "/$key in $file" "the saved copy is missing or damaged: $backup" "$backup"
            return
        fi
        [ "$was" = "null" ] || return 0
    fi
    if [ "$dry" = 1 ]; then printf 'DRY: would restore /%s to null in %s\n' "$key" "$file"; return 0; fi
    jq --arg k "$key" '.[$k] = null' "$file" | _provread_atomic_write "$file" || { _provread_err "cannot write $file"; return 1; }
}

prov_read_drop_env_if_ours() {
    local file="$1"
    shift
    prov_read_drop_empty_if_ours "$file" env "$@"
}

_PROV_READ_IID="" _PROV_READ_MODE="" PROV_READ_N_REMOVED=0 PROV_READ_N_RESTORED=0
PROV_READ_N_KEPT=0 PROV_READ_N_FAILED=0 _PROV_READ_FAILED_BACKUPS="" _PROV_READ_DONE_BACKUPS=""
_PROV_READ_OUTCOMES="" PROV_READ_LAST_IID=""

prov_read_session_begin() {
    local mode="$1"
    shift
    _PROV_READ_MODE="$mode"
    PROV_READ_N_REMOVED=0 PROV_READ_N_RESTORED=0 PROV_READ_N_KEPT=0 PROV_READ_N_FAILED=0
    _PROV_READ_FAILED_BACKUPS=""
    _PROV_READ_DONE_BACKUPS=""
    _PROV_READ_OUTCOMES=""
    [ "${PROV_READ_STATE:-}" = "ok" ] || return 0
    _PROV_READ_IID=$(_prov_new_iid)
    [ "$mode" = "dry" ] && return 0
    local argv='[]' a
    for a in "$@"; do argv=$(jq -nc --argjson acc "$argv" --arg v "$a" '$acc + [$v]') || return 1; done
    _prov_append "$(jq -nc --arg t "$(_prov_now)" --arg iid "$_PROV_READ_IID" --argjson argv "$argv" \
        --arg mode "$mode" --argjson rows "${PROV_READ_ROWS:-0}" --argjson bad "${PROV_READ_BAD_ROWS:-0}" \
        --argjson unknown "${PROV_READ_UNKNOWN_ROWS:-0}" \
        --arg op "${PROV_READ_PROJECT:+project-}uninstall-begin" '{t:$t,iid:$iid,op:$op,argv:$argv,mode:$mode,ledger_rows:$rows,ledger_bad_rows:$bad,ledger_unknown_rows:$unknown}')" || return 1
}

prov_read_outcome() {
    local status="$1" u="$2" reason="$3" backup="${4:-}" detail="${5:-}" _rec
    local snap=""
    case "$status" in removed|restored) snap=$(printf '%s' "$u" | jq -r '.eff_snap // empty' 2>/dev/null) ;; esac
    case "$status" in removed) PROV_READ_N_REMOVED=$((PROV_READ_N_REMOVED + 1))
            [ -n "$backup" ] && _PROV_READ_DONE_BACKUPS="$_PROV_READ_DONE_BACKUPS
$backup"
            [ -n "$snap" ] && _PROV_READ_DONE_BACKUPS="$_PROV_READ_DONE_BACKUPS
$snap" ;;
        restored) PROV_READ_N_RESTORED=$((PROV_READ_N_RESTORED + 1))
            [ -n "$backup" ] && _PROV_READ_DONE_BACKUPS="$_PROV_READ_DONE_BACKUPS
$backup"
            [ -n "$snap" ] && _PROV_READ_DONE_BACKUPS="$_PROV_READ_DONE_BACKUPS
$snap" ;;
        kept) PROV_READ_N_KEPT=$((PROV_READ_N_KEPT + 1)) ;;
        failed) PROV_READ_N_FAILED=$((PROV_READ_N_FAILED + 1))
            [ -n "$backup" ] && _PROV_READ_FAILED_BACKUPS="$_PROV_READ_FAILED_BACKUPS
$backup" ;;
        *) _provread_err "prov_read_outcome: bad status $status"; return 2 ;;
    esac
    _rec=$(printf '%s' "$u" | jq -c --arg st "$status" --arg reason "$reason" --arg bk "$backup" --arg detail "$detail" \
        '{st:$st,reason:$reason,kind:(.kind // ""),path:(.path // ""),unit:(.unit // ""),
          backup:(if $bk != "" then $bk else (.eff_pre.backup? // "") end),snap:(.eff_snap // ""),detail:$detail}' 2>/dev/null) || _rec=""
    [ -n "$_rec" ] && _PROV_READ_OUTCOMES="$_PROV_READ_OUTCOMES$_rec
"
    [ "${_PROV_READ_MODE:-}" = "dry" ] && return 0
    [ -n "${_PROV_READ_IID:-}" ] || return 0
    local ref path unit kind
    ref=$(printf '%s' "$u" | jq -r '.ref // ""')
    path=$(printf '%s' "$u" | jq -r '.path // empty')
    unit=$(printf '%s' "$u" | jq -r '.unit // empty')
    kind=$(printf '%s' "$u" | jq -r '.kind // ""')
    _prov_append "$(jq -nc --arg t "$(_prov_now)" --arg iid "$_PROV_READ_IID" --arg op "$status" --arg ref "$ref" \
        --argjson path "$(_prov_str_or_null "$path")" --argjson unit "$(_prov_str_or_null "$unit")" \
        --arg kind "$kind" --arg reason "$reason" --argjson bk "$(_prov_str_or_null "$backup")" \
        '{t:$t,iid:$iid,op:$op,ref:$ref}
         + (if $path != null then {path:$path} else {} end)
         + (if $unit != null then {unit:$unit} else {} end)
         + {kind:$kind,reason:$reason}
         + (if $bk != null then {backup_used:$bk} else {} end)')" || return 1
}

prov_read_session_end() {
    local status="$1"
    case "$status" in ok|halted) ;; *) _provread_err "prov_read_session_end: status must be ok|halted"; return 2 ;; esac
    if [ "${_PROV_READ_MODE:-}" != "dry" ] && [ -n "${_PROV_READ_IID:-}" ]; then
        _prov_append "$(jq -nc --arg t "$(_prov_now)" --arg iid "$_PROV_READ_IID" --arg status "$status" \
            --argjson removed "$PROV_READ_N_REMOVED" --argjson restored "$PROV_READ_N_RESTORED" \
            --argjson kept "$PROV_READ_N_KEPT" --argjson failed "$PROV_READ_N_FAILED" \
            --arg op "${PROV_READ_PROJECT:+project-}uninstall-end" '{t:$t,iid:$iid,op:$op,status:$status,removed:$removed,restored:$restored,kept:$kept,failed:$failed}')" || return 1
    fi
    PROV_READ_LAST_IID="${_PROV_READ_IID:-}"
    _PROV_READ_IID=""
}

prov_read_prune_backups() {
    local dir bdir f is_done done_list units u backup snap
    dir=$(prov_dir) || return 1
    bdir="$dir/provenance-backups"
    [ -e "$bdir" ] || return 0
    if [ -L "$bdir" ]; then _provread_err "refusing symlink $bdir"; return 1; fi
    done_list="$_PROV_READ_DONE_BACKUPS
"
    if [ -n "${PROV_READ_FOLD:-}" ] && [ -f "$PROV_READ_FOLD" ]; then
        units=$(prov_read_units)
        while IFS= read -r u; do
            [ -n "$u" ] || continue
            backup=$(printf '%s' "$u" | jq -r '.eff_pre.backup // empty')
            snap=$(printf '%s' "$u" | jq -r '.eff_snap // empty')
            [ -n "$backup$snap" ] || continue
            prov_read_unit_resolved "$u" "" || continue
            [ -n "$backup" ] && done_list="$done_list$backup
"
            [ -n "$snap" ] && done_list="$done_list$snap
"
        done <<EOF
$units
EOF
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        is_done=0
        case "$done_list" in *"
$f
"*) is_done=1 ;; esac
        [ "$is_done" = 1 ] && _provread_guarded rm -f -- "$f"
    done <<EOF
$(find "$bdir" -type f 2>/dev/null)
EOF
    _provread_guarded : -- "$bdir"
    find "$bdir" -type d -empty -delete 2>/dev/null
    return 0
}

_prov_read_owned_projects() {
    jq -Rnr --arg u "$1" --arg s "$2" '
        reduce (inputs | fromjson? | objects
                | select(.op == "register" and .kind == "plugin" and .unit == $u
                         and .cli_scope == $s and (.project_path // "") != "")) as $r
            ({}; .[$r.project_path] = (.[$r.project_path] == true or ($r.preexisted | tostring) != "true"))
        | if length == 0 then "plugin\t\($u)\t\($s)"
          else to_entries[] | select(.value) | "plugin\t\($u)\t\($s)\t\(.key)" end
    ' "$(prov_ledger_path)"
}

prov_read_owned() {
    local outfile="$1" units u v kind unit cli_scope
    : > "$outfile"
    if [ -z "${PROV_READ_FOLD:-}" ] || [ ! -f "$PROV_READ_FOLD" ]; then return 0; fi
    units=$(prov_read_units --kind plugin --kind marketplace)
    while IFS= read -r u; do
        [ -z "$u" ] && continue
        v=$(prov_read_verdict "$u") || continue
        [ "${v%% *}" = "remove" ] || continue
        kind=$(printf '%s' "$u" | jq -r '.kind')
        unit=$(printf '%s' "$u" | jq -r '.unit // ""')
        cli_scope=$(printf '%s' "$u" | jq -r '.fields.cli_scope // ""')
        case "$kind:$cli_scope" in
            plugin:project | plugin:local) _prov_read_owned_projects "$unit" "$cli_scope" >> "$outfile" ;;
            *) printf '%s\t%s\t%s\n' "$kind" "$unit" "$cli_scope" >> "$outfile" ;;
        esac
    done <<EOF
$units
EOF
}

# shellcheck disable=SC2016  # a jq program: $op and $reason are jq bindings
PROV_READ_HANDLED_JQ='def handled($op; $reason): $op == "restored" or $op == "removed"
    or ($op == "kept" and ($reason | IN("user-modified", "already-absent", "no-systemctl", "unrecorded-plugin") | not));'

_provread_held_units() {
    local u units
    units=$(prov_read_units) || return 1
    units=$(printf '%s' "$units" | jq -c --slurpfile recs <(printf '%s' "$1") "$PROV_READ_HANDLED_JQ"'
        ([$recs[0][] | select(handled(.st; .reason)) | [.path, .unit]]) as $done
        | select((.path // "") != "" and (.eff_pre.backup? // "") != "")
        | select([.path, (.unit // "")] as $key | $done | index([$key]) == null)') || return 1
    while IFS= read -r u; do
        [ -n "$u" ] || continue
        prov_read_unit_resolved "$u" "" || printf '%s\n' "$u"
    done <<EOF
$units
EOF
}

_provread_shq() {
    local q
    case "$1" in
        ''|*[!A-Za-z0-9_./:@+=,-]*) q=$(printf '%sx' "$1" | env LC_ALL=C sed "s/[\\']/'\\\\&'/g"); printf "'%s'" "${q%x}" ;;
        *) printf '%s' "$1" ;;
    esac
}

prov_read_reconcile_report() {
    local iid="${_PROV_READ_IID:-${PROV_READ_LAST_IID:-}}"
    [ -n "$iid" ] || return 0
    local dry="" ledger="ledger $iid, " nunits recs nl=$'\n' odd reason kind path unit backup snap detail why shown dir d held held_units q_path q_mine q_backup
    local needs='(.st == "failed" or (.st == "kept" and (.reason | IN("user-modified","block-malformed","block-unrecorded-modified","identity-unreadable","no-backup"))))'
    local resolved='(.st == "kept" and (.reason | IN("already-base","container-children")))'
    [ "${_PROV_READ_MODE:-}" = "dry" ] && { dry="DRY: "; ledger=""; }
    nunits=$(prov_read_units 2>/dev/null | grep -c . || true)
    recs=$(printf '%s' "$_PROV_READ_OUTCOMES" | jq -cs '.' 2>/dev/null) || recs=""
    [ -n "$recs" ] || recs='[]'
    printf '%sReconcile report - %s%s units\n' "$dry" "$ledger" "${nunits:-0}"
    local c_rm c_rs c_ab c_sg c_nd c_skn c_sk
    c_rm=$(printf '%s' "$recs" | jq '[.[] | select(.st == "removed")] | length')
    c_rs=$(printf '%s' "$recs" | jq '[.[] | select(.st == "restored")] | length')
    c_ab=$(printf '%s' "$recs" | jq '[.[] | select(.st == "kept" and .reason == "already-base")] | length')
    c_sg=$(printf '%s' "$recs" | jq '[.[] | select(.st == "kept" and .reason == "container-children")] | length')
    c_nd=$(printf '%s' "$recs" | jq "[.[] | select($needs)] | length")
    c_skn=$(printf '%s' "$recs" | jq "[.[] | select(.st == \"kept\" and ($needs | not) and ($resolved | not))] | length")
    c_sk=$(printf '%s' "$recs" | jq -r "[.[] | select(.st == \"kept\" and ($needs | not) and ($resolved | not)) | .reason] | group_by(.) | map(\"\(.[0]) \(length)\") | join(\", \")")
    printf '  reverted  %3d  (removed %d, restored %d, already-base %d, surgical %d)\n' \
        "$((c_rm + c_rs + c_ab + c_sg))" "$c_rm" "$c_rs" "$c_ab" "$c_sg"
    printf '  skipped   %3d  (%s)\n' "$c_skn" "${c_sk:-none}"
    printf '  NEEDS YOU %3d\n' "$c_nd"
    while IFS= read -r -d '' odd && IFS= read -r -d '' reason && IFS= read -r -d '' kind && IFS= read -r -d '' path \
        && IFS= read -r -d '' unit && IFS= read -r -d '' backup && IFS= read -r -d '' snap && IFS= read -r -d '' detail; do
        case "$reason" in
            user-modified) why="changed since install" ;;
            block-malformed) why="himmel's block markers are torn, duplicated or unreadable" ;;
            block-unrecorded-modified) why="no install record, and the block is not himmel's template text" ;;
            identity-unreadable) why="could not verify it is himmel's" ;;
            no-backup) why="himmel has no readable saved copy to restore from" ;;
            step-failed) why="the step failed" ;;
            block-not-put-back) why="could not be put back as it was before himmel" ;;
            *) why="$reason" ;;
        esac
        shown="${path:-$unit}"
        [ "$unit" = "$shown" ] || [ -z "$unit" ] || kind="$kind  ${unit//$nl/\\n}"
        shown="${shown//$nl/\\n}"
        printf '    %s  %s  %s\n' "$shown" "${kind:-unit}" "$why"
        kind="${kind%%  *}"
        [ -n "$detail" ] && printf '      why: %s\n' "${detail//$nl/$nl           }"
        if [ "$kind" = "block" ]; then
            printf '      remove it by hand between the BEGIN/END markers (<!-- BEGIN HIMMEL:working-principles --> ... <!-- END HIMMEL:working-principles -->), then re-run uninstall.sh\n'
        elif [ "$kind" = "file" ] && [ "$odd" = false ] && [ -n "$backup" ] && [ -n "$path" ] && [ -r "$backup" ] && [[ "$path$backup" != *"$nl"* ]]; then
            q_path=$(_provread_shq "$path"); q_mine=$(_provread_shq "$path.mine"); q_backup=$(_provread_shq "$backup")
            printf '      what you had before himmel:  %s\n' "$backup"
            [ -n "$snap" ] && printf "      himmel's version:            %s\n" "${snap//$nl/\\n}"
            printf '      compare:  diff -u %s %s\n' "$q_backup" "$q_path"
            printf '      save yours, then take back what you had:  test ! -e %s && test ! -L %s && cp -p %s %s && cp %s %s\n' "$q_mine" "$q_mine" "$q_path" "$q_mine" "$q_backup" "$q_path"
        else
            printf '      review it by hand: %s\n' "$shown"
            if [ -n "$backup" ] && [ -r "$backup" ]; then
                printf '      what you had before himmel:  %s\n' "${backup//$nl/\\n}"
            elif [ -n "$backup" ]; then
                printf '      recorded backup is unavailable (missing or unreadable): %s\n' "${backup//$nl/\\n}"
            fi
            [ -n "$snap" ] && [ -r "$snap" ] && printf "      himmel's version:            %s\n" "${snap//$nl/\\n}"
        fi
    done < <(printf '%s' "$recs" | jq -j ".[] | select($needs) | ([.path, .backup, .snap] | map(tostring | explode | index(0) != null) | any) as \$odd | (\$odd, .reason, .kind, .path, .unit, .backup, .snap, .detail) | tostring | (explode | map(if . == 0 then 65533 else . end) | implode) + \"\\u0000\"" 2>/dev/null)
    if ! held_units=$(_provread_held_units "$recs"); then
        printf '  backups held: unknown, because the install record could not be read (--purge-state will refuse until it can be read)\n'
    fi
    held=$(printf '%s' "$held_units" | jq -rs '
        ([.[].eff_pre.backup] | unique | length) as $backups
        | ([.[].eff_snap // empty | select(. != "")] | unique | length) as $snaps
        | select($backups > 0)
        | "\($backups)" + (if $snaps > 0 then ", and \($snaps) of himmel'"'"'s own versions" else "" end)')
    [ -n "$held" ] && printf '  backups held: %s (not deleted; --purge-state will refuse until resolved, or add --keep-backups to retain them)\n' "$held"
    dir=$(prov_dir 2>/dev/null) || dir=""
    if [ -n "$dir" ]; then
        for d in "$dir"/retained-*; do
            [ -d "$d" ] || continue
            case "$(printf '%q' "$d")" in
                "\$'"*) printf '  retained from an earlier purge: %s  (delete it by hand when done)\n' "$d"; continue ;;
            esac
            printf '  retained from an earlier purge: %s  (rm -rf %q when done)\n' "$d" "$d"
        done
    fi
    return 0
}
