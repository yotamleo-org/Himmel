# shellcheck shell=bash

newmir() {
    M="$WORK/s-$1/HIMMEL"; mkdir -p "$M"
    printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\n' > "$WORK/s-$1/HIMMEL.versions.tsv"
}

mk() {
    local tail='\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n'
    [ "${MK_BARE:-0}" = 1 ] && tail=''
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "x"\npriority: "%s"\nlabels: %s\nfixVersions: %s\nparent: null\nlinks:\n  blocks: []\n  blocked_by: %s\n  relates: []\n---\n\n# %s: %s\n\n## Description\n\n%s'"$tail"'\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$1" "$7" "$8" > "$M/$1.md"
}

mk_platform_predicate_ticket() {
    mk HIMMEL-11001 'To Do' Medium '[]' '[]' '[]' 'fix the wsl path' 'Writes: scripts/lib/alpha.sh'
}

mk_platform_family_ticket() {
    mk HIMMEL-876 "To Do" High '[]' '["v1.0.1"]' '[]' "WSL station triage in docs/handover" "Edit docs/handover/fg-85.md."
}

retype() {
    sed "s/^type: \"Task\"/type: \"$2\"/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

reparent() { sed "s/^parent: null/parent: \"$2\"/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
