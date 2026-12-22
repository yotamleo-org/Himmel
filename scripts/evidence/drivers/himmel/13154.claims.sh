#!/usr/bin/env bash
skill="marketplace/plugins/himmel-ops/skills/add-model/SKILL.md"
bad=""
has() { grep -qF -e "$1" "$skill"; }
need() {
    local label="$1" n
    shift
    for n in "$@"; do
        if has "$n"; then echo "   $label: ($n)"; else echo "   $label: MISSING ($n)"; case " $bad " in *" $label "*) ;; *) bad="$bad $label" ;; esac; fi
    done
}
