#!/usr/bin/env bash
# evidence: the template ships only the vault marker and no sync plugin. An upgrade leaves existing app files alone.
# verify: fix
# mutate: templates/luna-second-brain/scripts/upgrade.sh::.obsidian/app.json) if [ -d "$VAULT_DIR/.obsidian" ]
set -uo pipefail
# not-shown: the luna-upgrade skill run on a VM, a real vault, and bash 3.2 (https://www.gnu.org/software/bash/manual/bash.html)
root="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}" || exit 2
tmpl="$root/templates/luna-second-brain"
failed=""
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: expected '$2', got '$3'"; failed="${failed:+$failed, }$1"; fi; }

marker="$(cd "$tmpl/.obsidian" && find . -type f | sort)" || exit 2
check "template ships only the vault marker under .obsidian" "yes" "$([ "$marker" = ./app.json ] && echo yes || echo no)"
optional="$(cd "$tmpl" && find . -path './optional/plugins/github-sync/*' -print)" || exit 2
check "the optional plugin is absent" "yes" "$([ -z "$optional" ] && echo yes || echo no)"
work="$(mktemp -d "${TMPDIR:?}/ev13315.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
state() { (cd "$1/.obsidian" && find . -type f -exec cksum {} + | sort -k3); }
upgrade() {
    bash "$tmpl/scripts/upgrade.sh" --template-dir "$tmpl" --vault-dir "$@" >"$work/step.log" 2>&1
    local rc=$?
    [ "$rc" = 0 ] || sed -E 's#[^[:space:]]*/[^[:space:]]*#<path>#g; s/[0-9]{6,}/<number>/g' "$work/step.log" | tail -n 5
    return "$rc"
}
for stamp in unstamped stamped; do
    for app in app noapp; do
        for mode in yes take-all; do
            v="$work/$stamp-$app-$mode"
            mkdir -p "$v/.obsidian/plugins/github-sync"
            for f in appearance.json core-plugins.json graph.json PLUGINS-SETUP.md community-plugins.json plugins/github-sync/manifest.json plugins/github-sync/main.js plugins/github-sync/data.json; do
                echo mine > "$v/.obsidian/$f"
            done
            [ "$app" = noapp ] || echo mine > "$v/.obsidian/app.json"
            [ "$stamp" = unstamped ] || printf '{"template":"luna-second-brain","version":"0.1.0"}\n' > "$v/.vault-template.json"
            before="$(state "$v")" || exit 2
            extra=""
            [ "$mode" = yes ] || extra=--take-all
            upgrade "$v" --yes ${extra:+"$extra"}; rc=$?
            check "$stamp $app $mode upgrade succeeds" "0" "$rc"
            after="$(state "$v")" || exit 2
            check "$stamp $app $mode upgrade leaves .obsidian alone" "same" "$([ "$after" = "$before" ] && echo same || echo changed)"
        done
    done
done
mkdir "$work/empty" || exit 2
upgrade "$work/empty" --yes
check "upgrade into an empty folder succeeds" "0" "$?"
check "upgrade into an empty folder writes the vault marker" "yes" "$([ -f "$work/empty/.obsidian/app.json" ] && echo yes || echo no)"
if [ -z "$failed" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: $failed"
exit 1
