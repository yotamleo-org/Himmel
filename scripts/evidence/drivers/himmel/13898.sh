#!/usr/bin/env bash
# evidence: a published graph map note holds the relative graph path with no folder identity, with --maps-id and with --maps-parent-id
# verify: fix
# mutate: scripts/graphify/refresh-graph-map.sh::SOURCE_GRAPH="$GRAPHIFY_OUT_NAME
# not-shown: notes already in a vault, which keep the old line until published again, and in git history after that (https://git-scm.com/docs/git-log)
set -uo pipefail
export HIMMEL_BILLED_OK=1
umask 077

src=$PWD
script="$src/scripts/graphify/refresh-graph-map.sh"
[ -f "$script" ] || { echo "EVIDENCE-CLAIM fails: no refresh-graph-map.sh at this commit"; exit 1; }
work=$(mktemp -d "${TMPDIR:?}/ev-13898.XXXXXX") || exit 2 # prim-ok: a made-up home, project and vault in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
unset HIMMEL_CONFIG_DIR GRAPHIFY_OUT
proj="$HOME/work/proj"
mkdir -p "$proj/graphify-out" || exit 2
(
    cd "$proj/graphify-out" || exit 2
    printf '%s\n' '# Graph Report' '' '## Summary' '- 4 nodes, 3 edges, 1 communities (1 shown)' '' \
        '## God Nodes (most connected)' '1. Core - 3 edges' >GRAPH_REPORT.md
) || exit 2

id_of() { stat -L -c '%d:%i' "$1" 2>/dev/null || stat -L -f '%d:%i' "$1"; }

publish() {
    local what="$1" maps="$2" rc=0 line
    shift 2
    (cd "$proj" && bash "$script" --name demo --corpus-root . --maps-dir "$maps" --title Demo --slug demo-map --no-update "$@") >"$work/publish.log" 2>&1 || rc=$?
    [ "$rc" = 0 ] || {
        sed -e "s|$src/||g" -e "s|$work/||g" "$work/publish.log" | tail -4
        echo "EVIDENCE-CLAIM fails: the publish $what ended $rc"
        exit 1
    }
    line=$(grep '^source_graph:' "$maps/demo-map.md") || line="no source_graph line"
    case "$line" in
        'source_graph: graphify-out/graph.json') echo "$what: the path is relative" ;;
        'source_graph: /'*)
            echo "$what: source_graph holds a full path"
            echo "EVIDENCE-CLAIM fails: the note published $what holds a full path"
            exit 1
            ;;
        *)
            echo "$what: $line"
            echo "EVIDENCE-CLAIM fails: the note published $what lacks the graph path"
            exit 1
            ;;
    esac
}

mkdir -p "$HOME/plain" "$HOME/byid" "$HOME/parent" || exit 2
publish "with no identity" "$HOME/plain"
publish "with --maps-id" "$HOME/byid" --maps-id "$(id_of "$HOME/byid")"
publish "with --maps-parent-id" "$HOME/parent/60-Maps" --maps-parent-id "$(id_of "$HOME/parent")"
echo "EVIDENCE-CLAIM holds"
