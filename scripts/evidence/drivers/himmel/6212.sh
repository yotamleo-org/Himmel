#!/usr/bin/env bash
# evidence: a worker's `worker-graph.sh explain` of a name in the map is answered from the index beside graph.json, without starting graphify.
# verify: fix
# not-shown: the time saved on the full map (measured on the Mac mini and the author's workstation); the index build itself, which needs graphify's own package
# mutate: scripts/graphify/worker-graph.sh::case "$rc" in 0|3) indexed=1 ;; esac
set -u

WG="$PWD/scripts/graphify/worker-graph.sh"
MI="$PWD/scripts/graphify/map-index.py"
[ -f "$WG" ] || { echo "setup: missing $WG"; exit 2; }

w="$(mktemp -d "${TMPDIR:-/tmp}/ev-6212.XXXXXX")" || { echo "setup: mktemp failed"; exit 2; } # prim-ok: standalone evidence driver
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME/.himmel" "$w/idx" "$w/bin" "$w/wt"

git init -q "$w/wt" || { echo "setup: git init failed"; exit 2; }
git -C "$w/wt" commit -q --allow-empty -m seed || { echo "setup: repo commit failed"; exit 2; }
printf '{"nodes":[],"built_at_commit":"%s"}\n' "$(git -C "$w/wt" rev-parse HEAD)" > "$w/idx/graph.json"
cat > "$w/bin/graphify" <<'SH'
#!/bin/sh
echo "$*" >> "${0%/*}/calls"
echo "FROM-GRAPHIFY $*"
SH
chmod +x "$w/bin/graphify"

if [ -f "$MI" ]; then
    python3 -I - "$MI" "$w/idx" "$w/bin/graphify" <<'PY' || { echo "setup: could not seed the index"; exit 2; }
import importlib.util, os, sqlite3, sys
spec = importlib.util.spec_from_file_location("map_index", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
d = sys.argv[2]
db = sqlite3.connect(os.path.join(d, m.NAME))
db.executescript(m.DDL)
db.execute("INSERT INTO node VALUES(?,?,?,'L1','code','','c','',0,?,?,?,?,?,?,'','')",
           ("a", "one.sh", "a/one.sh", "one.sh", "one.sh", m._tokens("one.sh"), "a", "a", m._tokens("a/one.sh")))
db.executemany("INSERT INTO meta VALUES(?,?)", [("schema", str(m.SCHEMA)),
               ("graph", m._stamp(os.path.join(d, "graph.json"))),
               ("graphify", m._stamp(os.path.realpath(sys.argv[3])))])
db.commit()
PY
fi

ask() { (cd "$w/wt" && HIMMEL_CONFIG_DIR="$HOME/.himmel" XDG_DATA_HOME="$w/xdg" WORKER_GRAPH_OUT="$w/idx" PATH="$w/bin:$PATH" bash "$WG" explain "$1" 2>"$w/err-$1"); }

bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }

known="$(ask one.sh)"; rc_known=$?
known_calls="$(cat "$w/bin/calls" 2>/dev/null)"
other="$(ask not-in-the-map)"; rc_other=$?
printf '%s\n' "$known" "$other"
check known-name-rc 0 "$rc_known"
known_by=graphify
[[ "$known" == "Node: one.sh"* ]] && known_by=index
other_by=other
[[ "$other" == "FROM-GRAPHIFY "* ]] && other_by=graphify
check known-name-answered-by index "$known_by"
check unknown-name-answered-by graphify "$other_by"
check known-name-graphify-calls "" "$known_calls"
check unknown-name-rc 0 "$rc_other"
asked=no
grep -q '^explain not-in-the-map' "$w/bin/calls" 2>/dev/null && asked=yes
check unknown-name-asked-of-graphify yes "$asked"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
cat "$w"/err-*
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
