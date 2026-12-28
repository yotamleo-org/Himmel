#!/usr/bin/env bash
# evidence: check-live-caller.sh uses plain-word fixed-string pre-filtering, check-marketplace-source-hermetic.sh reads each clean directory marketplace once, and worker-graph.sh reads built_at_commit from the last 4 KB of graph.json with full-file fallback.
# verify: fix
# not-shown: full repository 12-script wall-clock benchmark on a warm 100 MB graph (fixture uses synthetic repo, marketplace, and 10 KB padded graphs)
# mutate: scripts/check-marketplace-source-hermetic.sh::do [ "$d" != "$src_dir" ] || continue 2; done
set -u

LC="$PWD/scripts/testing/check-live-caller.sh"
MK="$PWD/scripts/check-marketplace-source-hermetic.sh"
WG="$PWD/scripts/graphify/worker-graph.sh"
for f in "$LC" "$MK" "$WG"; do [ -f "$f" ] || { echo "setup: missing $f"; exit 2; }; done

w="$(mktemp -d "${TMPDIR:?}/ev-13800.XXXXXX")" || { echo "setup: mktemp failed"; exit 2; } # prim-ok: standalone evidence driver
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME" "$w/spy"

bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }

echo "== 1. check-live-caller.sh uses -lIF pre-filter and still catches unwired scripts"
r="$w/repo"
mkdir -p "$r/scripts/testing" "$r/scripts/lint" "$r/scripts/tools" "$r/scripts/handover"
cp "$LC" "$r/scripts/testing/check-live-caller.sh"
cp "$PWD/scripts/lint/ticket-ref-allow.tsv" "$r/scripts/lint/ticket-ref-allow.tsv"
printf '#!/usr/bin/env bash\necho ok\n' > "$r/scripts/tools/wired-target.sh"
printf '#!/usr/bin/env bash\necho lonely\n' > "$r/scripts/tools/lonely-target.sh"
printf '#!/usr/bin/env bash\nbash scripts/tools/wired-target.sh\n' > "$r/scripts/handover/caller.sh"
if ! (git init -q "$r" && git -C "$r" add -A && git -C "$r" commit -qm seed); then
    echo "setup: repo commit failed"
    exit 2
fi
REAL_GIT="$(command -v git)"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/git.log"\nexec "%s" "$@"\n' "$w" "$REAL_GIT" > "$w/spy/git"
chmod +x "$w/spy/git"
(cd "$r" && PATH="$w/spy:$PATH" bash scripts/testing/check-live-caller.sh HEAD scripts/tools/wired-target.sh >/dev/null 2>&1); rc_ok=$?
(cd "$r" && bash scripts/testing/check-live-caller.sh HEAD scripts/tools/lonely-target.sh >/dev/null 2>&1); rc_unwired=$?
check live-caller-wired-rc 0 "$rc_ok"
check live-caller-unwired-rc 1 "$rc_unwired"
check live-caller-prefilter yes "$(grep -q '^grep -lIF ' "$w/git.log" && echo yes || echo no)"

echo "== 2. check-marketplace-source-hermetic.sh reads clean shared marketplace once and still flags bad one"
mkdir -p "$w/mkt/.claude-plugin" "$w/mkt-bad/.claude-plugin"
printf '{"plugins":[{"name":"p1","source":"./p1"},{"name":"p2","source":"./p2"}]}\n' > "$w/mkt/.claude-plugin/marketplace.json"
printf '{"plugins":[{"name":"evil","source":"ssh://example.invalid/x.git"}]}\n' > "$w/mkt-bad/.claude-plugin/marketplace.json"
printf '{"enabledPlugins":{"p1@s":true,"p2@s":true,"p3@s":true},"extraKnownMarketplaces":{"s":{"source":{"source":"directory","path":"%s/mkt"}}}}\n' "$w" > "$w/t-ok.json"
printf '{"enabledPlugins":{"evil@b":true},"extraKnownMarketplaces":{"b":{"source":{"source":"directory","path":"%s/mkt-bad"}}}}\n' "$w" > "$w/t-bad.json"
REAL_JQ="$(command -v jq)"
printf '#!/usr/bin/env bash\ncase "$*" in *"%s/mkt/.claude-plugin/marketplace.json"*) echo hit >> "%s/jq.hits" ;; esac\nexec "%s" "$@"\n' "$w" "$w" "$REAL_JQ" > "$w/spy/jq"
chmod +x "$w/spy/jq"
HIMMEL_SETTINGS_TEMPLATE="$w/t-ok.json" PATH="$w/spy:$PATH" bash "$MK" >/dev/null 2>&1; rc_mk_ok=$?
HIMMEL_SETTINGS_TEMPLATE="$w/t-bad.json" bash "$MK" >/dev/null 2>&1; rc_mk_bad=$?
if [ -f "$w/jq.hits" ]; then
    mk_hits="$(wc -l < "$w/jq.hits" | tr -d '[:space:]')"
else
    mk_hits=0
fi
check marketplace-ok-rc 0 "$rc_mk_ok"
check marketplace-bad-rc 1 "$rc_mk_bad"
check marketplace-read-once 2 "$mk_hits"

echo "== 3. worker-graph.sh reads tail 4KB first and falls back to full file when built_at_commit is at front"
mkdir -p "$w/gback" "$w/gfront" "$w/gbin"
printf '#!/bin/sh\necho STUB\n' > "$w/gbin/graphify"
chmod +x "$w/gbin/graphify"
pad="$(python3 -I -c 'print("a" * 10000)')"
[ "${#pad}" -eq 10000 ] || { echo "setup: python3 gave no padding"; exit 2; }
head_sha="$(git -C "$r" rev-parse HEAD)"
printf '{"pad":"%s","built_at_commit":"%s"}\n' "$pad" "$head_sha" > "$w/gback/graph.json"
printf '{"built_at_commit":"%s","pad":"%s"}\n' "$head_sha" "$pad" > "$w/gfront/graph.json"
REAL_GREP="$(command -v grep)"
cat > "$w/spy/grep" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in
        */gback/graph.json) echo full >> "$w/grep.hits" ;;
    esac
done
exec "$REAL_GREP" "\$@"
EOF
chmod +x "$w/spy/grep"
(cd "$r" && WORKER_GRAPH_OUT="$w/gback" PATH="$w/spy:$w/gbin:$PATH" bash "$WG" explain x >"$w/gb.out" 2>"$w/gb.err"); rc_gb=$?
(cd "$r" && WORKER_GRAPH_OUT="$w/gfront" PATH="$w/gbin:$PATH" bash "$WG" explain x >"$w/gf.out" 2>"$w/gf.err"); rc_gf=$?
check worker-graph-tail-rc 0 "$rc_gb"
check worker-graph-tail-no-full-grep no "$([ -s "$w/grep.hits" ] && echo yes || echo no)"
check worker-graph-front-rc 0 "$rc_gf"
check worker-graph-front-freshness-known yes "$(grep -q 'freshness unknown' "$w/gf.err" && echo no || echo yes)"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
