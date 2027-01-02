#!/usr/bin/env bash
# vm-places.sh — the one reader of vm.places in ~/.himmel/config.json: where this user's tests may run, in order.
# standalone-cli: operator — `list` shows the chosen places
# Usage: vm-places.sh list | entry <kind> | exit 0 listed or set (empty list: nothing is rented), 1 kind not listed, 2 usage or a bad list, 3 vm.places not set.

if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
# shellcheck source=lane-grants.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lane-grants.sh" || return 2 2>/dev/null || exit 2

# shellcheck disable=SC2016
_VM_PLACES_JQ='
def text: type == "string" and length > 0 and (test("[\\x00-\\x1f\\x7f]") | not);
def plain: text and (startswith("-") | not);
def word: plain and (test("\\s") | not);
def name: type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9_-]*\\z");
def count: type == "number" and . >= 1 and . == floor;
def valid($k; $kind):
    if $k == "atOnce" or $k == "startsPerDay" then count
    elif $kind == "instabox" and $k == "macMinutesPerDay" then count
    elif $kind == "instabox" and $k == "macSnapshot" then name
    elif $kind == "instabox" and $k == "maxCredit" then type == "number" and . > 0
    elif ($kind == "boat" or $kind == "instabox") and $k == "never" then type == "array" and all(.[]; . == "unpublished" or . == "internal")
    elif $kind == "ssh" and $k == "ssh" then word
    elif $kind == "ssh" and $k == "port" then count and . <= 65535
    elif $kind == "ssh" and $k == "identity" then plain
    elif $kind == "ssh" and $k == "t3EnvironmentId" then type == "string" and test("\\A[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\\z")
    elif ($kind == "boat" or $kind == "instabox") and $k == "snapshot" then name
    elif $kind == "instabox" and $k == "org" then name
    elif $kind == "instabox" and $k == "policyDir" then text and startswith("/")
    elif $kind == "instabox" and $k == "repository" then type == "string" and test("\\Ahttps://github\\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\\z") and (endswith(".git") | not)
    else null end;
def required:
    if .kind == "ssh" then ["ssh"]
    elif .kind == "instabox" then ["org", "repository", "policyDir", "atOnce", "startsPerDay"]
    else [] end;
def problem:
    if type != "object" then "an entry is not an object"
    elif (.kind | IN("local-vm", "ssh", "google", "boat", "instabox")) | not then "unknown kind \(.kind | tojson)"
    else . as $e
        | ([required[] | . as $k | select($e | has($k) | not) | "\($e.kind): \($k) is missing"]
           + [$e | to_entries[] | select(.key != "kind") | .key as $k | (.value | valid($k; $e.kind)) as $ok
                | if $ok == null then "\($e.kind): unknown field \($k)" elif $ok then empty else "\($e.kind): \($k) is not valid" end])
        | first // empty
    end;
'

vm_places_load() {
    local cfg="${HOME:-}/.himmel/config.json" out
    VM_PLACES="" VM_PLACES_NOTE=""
    case "${HOME:-}" in /*) ;; *) VM_PLACES_NOTE="HOME is not an absolute directory"; return 2 ;; esac
    [ -e "$cfg" ] || [ -L "$cfg" ] || return 3
    [ -f "$cfg" ] || { VM_PLACES_NOTE="$cfg is not a regular file"; return 2; }
    command -v jq >/dev/null 2>&1 || { VM_PLACES_NOTE="jq not found, cannot read $cfg"; return 2; }
    out=$(jq -cs "$_VM_PLACES_JQ"'
        if length != 1 or (.[0] | type) != "object" then {bad: "the file is not one JSON object"}
        else .[0]
            | if has("vm") | not then {unset: true}
              elif (.vm | type) != "object" then {bad: "vm is not an object"}
              elif .vm | has("places") | not then {unset: true}
              elif (.vm.places | type) != "array" then {bad: "vm.places is not a list"}
              else .vm.places as $p
                  | ([$p[] | problem] | first) as $why
                  | if $why then {bad: "vm.places: \($why)"}
                    elif ([$p[].kind] | length) != ([$p[].kind] | unique | length) then {bad: "vm.places: a kind is listed twice"}
                    else {places: $p} end
              end
        end' "$cfg" 2>/dev/null) || { VM_PLACES_NOTE="cannot parse $cfg"; return 2; }
    [ "$out" != '{"unset":true}' ] || return 3
    if VM_PLACES_NOTE=$(jq -er .bad <<<"$out"); then return 2; fi
    VM_PLACES_NOTE=""
    lane_config_trusted "$cfg" ||
        { VM_PLACES_NOTE="$cfg is a link, or it or its folder can be written by others"; return 2; }
    VM_PLACES=$(jq -c .places <<<"$out")
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -uo pipefail
    case "${1:-}:$#" in
        list:1 | entry:2) ;;
        *) echo "usage: vm-places.sh list | entry <kind>" >&2; exit 2 ;;
    esac
    vm_places_load
    rc=$?
    [ "$rc" != 2 ] || echo "vm-places: $VM_PLACES_NOTE" >&2
    [ "$rc" = 0 ] || exit "$rc"
    if [ "$1" = list ]; then
        jq -r '.[].kind' <<<"$VM_PLACES"
    else
        jq -ce --arg k "$2" '.[] | select(.kind == $k)' <<<"$VM_PLACES" || exit 1
    fi
fi
