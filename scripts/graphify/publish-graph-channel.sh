#!/usr/bin/env bash
# publish-graph-channel.sh — publish one himmel graph (graph.json.gz with graph.json.sha256, plain graph.json while it is at or below the size limit, GRAPH_REPORT.md without its community member names, manifest.json, built_at_commit) as one orphan commit on the graph-data branch that adopters fetch in himmel-update.sh.
# Refuses an unpublishable graph or a gitleaks/host-path hit and pushes nothing when the tree matches the tip; every failure raises a cadence alert (graph-channel-publish).
# Usage: publish-graph-channel.sh --src <graphify-out dir> --repo <checkout> [--remote <name|url>] [--log <path>]; exit 0 ok, 1 usage, 2 unpublishable, 3 scan hit, 4 scan failed, 5 git/push failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || { echo "publish-graph-channel: cannot load scripts/lib/prim.sh" >&2; exit 5; }
BRANCH_REF="refs/heads/graph-data"
WORKER="graph-channel-publish"
ALERT="${GRAPH_CHANNEL_ALERT:-$REPO_ROOT/scripts/luna/cadence-alert.sh}"
GITLEAKS="${GRAPH_CHANNEL_GITLEAKS:-gitleaks}"
FILES="graph.json GRAPH_REPORT.md manifest.json"
SIZE_LIMIT="${GRAPH_CHANNEL_SIZE_LIMIT:-104857600}"
SIZE_WARN="${GRAPH_CHANNEL_SIZE_WARN:-94371840}"
UNPACK_LIMIT="${GRAPH_CHANNEL_UNPACK_LIMIT:-536870912}"
HOST_PATH_RE='(/Users/|[A-Za-z]:\\Users\\|[A-Za-z]:/Users/|\\Users\\|/home/[^/]+/|(^|[/\\])AppData([/\\]|$)|/tmp/claude-[0-9]+/|/var/folders/)'

SRC="" REPO="" REMOTE="${GRAPH_CHANNEL_REMOTE:-origin}" LOG="-"
usage() { echo "usage: publish-graph-channel.sh --src <graphify-out dir> --repo <git checkout> [--remote <name or url>] [--log <path>]" >&2; exit 1; }
while [ $# -gt 0 ]; do
    case "$1" in
        --src) [ $# -ge 2 ] || usage; SRC="$2"; shift 2 ;;
        --repo) [ $# -ge 2 ] || usage; REPO="$2"; shift 2 ;;
        --remote) [ $# -ge 2 ] || usage; REMOTE="$2"; shift 2 ;;
        --log) [ $# -ge 2 ] || usage; LOG="$2"; shift 2 ;;
        -h|--help) usage ;;
        *) echo "publish-graph-channel: unknown argument '$1'" >&2; usage ;;
    esac
done
[ -n "$SRC" ] && [ -n "$REPO" ] && [ -n "$REMOTE" ] || usage

STAGE=""
# shellcheck disable=SC2329  # run by the EXIT trap below
cleanup() { [ -z "$STAGE" ] || rm -rf "$STAGE"; }
trap cleanup EXIT

refuse() {
    bash "$ALERT" fail "$WORKER" "graph-data publish blocked: $2" "$LOG" \
        "the published graph must be complete and clean" "fix the named file, the next cadence fire retries" >/dev/null 2>&1 || true
    echo "publish-graph-channel: BLOCKED $2" >&2
    exit "$1"
}

for f in $FILES; do
    [ -f "$SRC/$f" ] || refuse 2 "$f missing from $SRC"
done
python3 -c 'import json,sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
sys.exit(0 if isinstance(d, dict) and isinstance(d.get("files"), dict) and d["files"] else 1)' \
    "$SRC/semantic-manifest.json" 2>/dev/null \
    || refuse 2 "the graph carries no semantic layer (semantic-manifest.json missing or empty)"

STAGE="$(tmpdir)" || refuse 5 "could not create a staging dir"
for f in $FILES; do
    cp "$SRC/$f" "$STAGE/$f" || refuse 5 "could not stage $f"
done
BAC="$(bash "$HERE/check-graph-freshness.sh" --out "$STAGE" --print-built-at 2>/dev/null)" \
    || refuse 2 "graph.json has no literal built_at_commit"
printf '%s\n' "$BAC" > "$STAGE/built_at_commit" || refuse 5 "could not write built_at_commit"
python3 -c 'import json,sys
raw = open(sys.argv[1], "rb").read()
body = json.dumps(json.loads(raw), ensure_ascii=raw.isascii(), separators=(",", ":")).encode("utf-8")
with open(sys.argv[1], "wb") as out:
    out.write(body + (b"\n" if raw.endswith(b"\n") else b""))' "$STAGE/graph.json" \
    || refuse 2 "graph.json could not be written without blanks"
python3 -c 'import re,sys
raw = open(sys.argv[1], "rb").read()
raw = re.sub(rb"(?m)^(Nodes \([0-9]+\):).*", rb"\1", raw)
with open(sys.argv[1], "wb") as out:
    out.write(raw)' "$STAGE/GRAPH_REPORT.md" \
    || refuse 2 "GRAPH_REPORT.md could not be written without its community member names"

for f in $FILES built_at_commit; do
    hp_rc=0
    grep -Eq -- "$HOST_PATH_RE" "$STAGE/$f" || hp_rc=$?
    [ "$hp_rc" != 0 ] || refuse 3 "file=$f rule=host-path"
    [ "$hp_rc" = 1 ] || refuse 4 "file=$f rule=host-path-error (grep exited $hp_rc, the file was not searched)"
done
command -v "$GITLEAKS" >/dev/null 2>&1 || refuse 4 "file=all rule=gitleaks-missing (no gitleaks on PATH, the scan cannot run)"
REPORT="$STAGE.gitleaks.json"
gl_rc=0
"$GITLEAKS" detect --no-git --no-banner --redact --log-level error -f json -r "$REPORT" \
    --config "$REPO_ROOT/.gitleaks.toml" --source "$STAGE" >/dev/null 2>&1 || gl_rc=$?
case "$gl_rc" in
    0) rm -f "$REPORT" ;;
    1)
        hits="$(python3 -c 'import json,os,sys
seen = []
for f in json.load(open(sys.argv[1], encoding="utf-8")):
    k = "file=%s rule=%s" % (os.path.basename(f.get("File", "?")), f.get("RuleID", "?"))
    if k not in seen:
        seen.append(k)
print("; ".join(seen) or "file=? rule=?")' "$REPORT" 2>/dev/null || echo "file=? rule=unreadable-report")"
        rm -f "$REPORT"
        refuse 3 "$hits"
        ;;
    *) rm -f "$REPORT"; refuse 4 "file=all rule=gitleaks-error (gitleaks exited $gl_rc)" ;;
esac

python3 -c 'import gzip,hashlib,io,sys
src, packed, sums = sys.argv[1:4]
raw = open(src, "rb").read()
out = io.BytesIO()
with gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=out, mtime=0) as z:
    z.write(raw)
body = out.getvalue()
with open(packed, "wb") as fh:
    fh.write(body)
lines = "%s  graph.json.gz\n%s  graph.json\n" % (hashlib.sha256(body).hexdigest(), hashlib.sha256(raw).hexdigest())
with open(sums, "wb") as fh:
    fh.write(lines.encode("ascii"))' "$STAGE/graph.json" "$STAGE/graph.json.gz" "$STAGE/graph.json.sha256" \
    || refuse 2 "graph.json could not be packed"

PLAIN=graph.json
for f in $FILES built_at_commit graph.json.gz graph.json.sha256; do
    size="$(wc -c < "$STAGE/$f")" || refuse 5 "could not read the size of $f"
    size="${size//[[:space:]]/}"
    if [ "$f" = graph.json ] && [ "$size" -gt "$UNPACK_LIMIT" ]; then
        refuse 2 "file=$f rule=unpack-limit: $size bytes is more than the $UNPACK_LIMIT bytes himmel-update.sh unpacks, nothing is pushed and the last published graph stays"
    fi
    if [ "$f" = graph.json ] && [ "$size" -gt "$SIZE_LIMIT" ]; then
        PLAIN=""
        echo "publish-graph-channel: WARNING graph.json is $size bytes, above the limit of $SIZE_LIMIT bytes: it is left out and graph.json.gz stands for it, which a himmel-update.sh that cannot read it does not take" >&2
        continue
    fi
    [ "$size" -le "$SIZE_LIMIT" ] || refuse 2 "file=$f rule=size-limit: $size bytes is above the limit of $SIZE_LIMIT bytes, nothing is pushed and the last published graph stays"
    [ "$size" -lt "$SIZE_WARN" ] || echo "publish-graph-channel: WARNING $f is $size bytes, the limit is $SIZE_LIMIT bytes (warns from $SIZE_WARN)" >&2
done

G=(git -C "$REPO")
tree_in=""
for f in GRAPH_REPORT.md built_at_commit $PLAIN graph.json.gz graph.json.sha256 manifest.json; do
    blob="$("${G[@]}" hash-object -w -- "$STAGE/$f")" || refuse 5 "git hash-object failed for $f"
    tree_in="$tree_in$(printf '100644 blob %s\t%s' "$blob" "$f")
"
done
tree="$(printf '%s' "$tree_in" | "${G[@]}" mktree)" || refuse 5 "git mktree failed"
ls_out="$("${G[@]}" ls-remote "$REMOTE" "$BRANCH_REF" 2>/dev/null)" || refuse 5 "git ls-remote $REMOTE failed"
old="${ls_out%%[[:space:]]*}"
if [ -n "$old" ]; then
    "${G[@]}" --no-replace-objects cat-file -e "$old^{commit}" 2>/dev/null \
        || "${G[@]}" fetch --quiet --no-tags --no-write-fetch-head "$REMOTE" "$BRANCH_REF" >/dev/null 2>&1
    if [ "$("${G[@]}" --no-replace-objects rev-parse --verify --quiet "$old^{tree}" 2>/dev/null)" = "$tree" ]; then
        bash "$ALERT" clear "$WORKER" >/dev/null 2>&1 || true
        echo "publish-graph-channel: graph-data unchanged at $old (built at $BAC)"
        exit 0
    fi
fi
commit="$(GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-himmel graph publisher}" GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-graph-publisher@himmel.invalid}" \
    GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-himmel graph publisher}" GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-graph-publisher@himmel.invalid}" \
    "${G[@]}" commit-tree "$tree" -m "chore(graphify): graph-data built at $BAC")" || refuse 5 "git commit-tree failed"
push_err="$STAGE.push.err"
if ! BRANCH_NAME_OK=1 PUSH_FOREIGN_REF_OK=1 SKIP_CR=1 "${G[@]}" push --quiet "--force-with-lease=$BRANCH_REF:$old" "$REMOTE" "$commit:$BRANCH_REF" 2>"$push_err"; then
    cat "$push_err" >&2
    why="$(grep -E -m1 '^(ERROR:|check-[A-Za-z-]+: |→ code-review: .*refusing|pre-push\.legacy: | ! \[)' "$push_err" | cut -c1-300)"
    rm -f "$push_err"
    if [ -n "$why" ]; then
        refuse 5 "git push to $BRANCH_REF failed: $why"
    fi
    refuse 5 "git push to $BRANCH_REF failed (no refusal line recognised, see the push output)"
fi
rm -f "$push_err"

bash "$ALERT" clear "$WORKER" >/dev/null 2>&1 || true
echo "publish-graph-channel: published graph-data $commit (built at $BAC)"
exit 0
